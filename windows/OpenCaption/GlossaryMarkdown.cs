using System.Text;
using System.Text.RegularExpressions;

namespace OpenCaption;

internal static class GlossaryMarkdown
{
    internal sealed record Block(string? Text, string[][]? Rows, bool IsCode = false);

    public static IEnumerable<Block> Parse(string markdown)
    {
        var lines = markdown.ReplaceLineEndings("\n").Split('\n');
        char? fence = null;
        for (var index = 0; index < lines.Length; index++)
        {
            var trimmed = lines[index].Trim();
            if (trimmed.StartsWith("```") || trimmed.StartsWith("~~~"))
            {
                if (fence is null) { fence = trimmed[0]; continue; }
                if (trimmed[0] == fence && trimmed.All(character => character == fence))
                {
                    fence = null;
                    continue;
                }
            }
            if (fence is not null)
            {
                yield return new(lines[index], null, true);
                continue;
            }
            var header = Cells(lines[index]);
            var separator = index + 1 < lines.Length ? Cells(lines[index + 1]) : null;
            if (header is null || separator is null || separator.Length != header.Length ||
                !separator.All(cell => Regex.IsMatch(cell, "^:?-{1,}:?$")))
            {
                yield return new(lines[index], null);
                continue;
            }

            var rows = new List<string[]> { header };
            index += 2;
            while (index < lines.Length && Cells(lines[index]) is { } row)
            {
                rows.Add(Enumerable.Range(0, header.Length)
                    .Select(column => column < row.Length ? row[column] : "").ToArray());
                index++;
            }
            index--;
            yield return new(null, rows.ToArray());
        }
    }

    private static string[]? Cells(string text)
    {
        var line = text.Trim();
        if (line.StartsWith(@"\|")) line = line[1..];
        if (line.EndsWith(@"|\")) line = line[..^1];
        var cells = Regex.Split(line, @"(?<!\\)\|");
        if (cells.Length < 2) return null;
        if (line.StartsWith('|')) cells = cells[1..];
        if (line.EndsWith('|') && cells.Length > 0 && cells[^1].Length == 0) cells = cells[..^1];
        return cells.Length < 2 ? null : cells.Select(cell => cell.Replace(@"\|", "|").Trim()).ToArray();
    }

    public static string Plain(string text) => Regex.Replace(text.Trim(), @"(\*\*|__|`)(.+?)\1", "$2");

    public static IReadOnlyDictionary<string, string> Terms(string markdown, string targetName, string targetCode)
    {
        var terms = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var block in Parse(markdown))
        {
            if (block.Rows is not { } rows) continue;
            var columns = rows[0];
            var preferred = Array.FindIndex(columns, column =>
            {
                var heading = Plain(column);
                return heading.Equals(targetName, StringComparison.OrdinalIgnoreCase) ||
                    heading.Equals(targetCode, StringComparison.OrdinalIgnoreCase) ||
                    heading.Equals($"Preferred {targetName}", StringComparison.OrdinalIgnoreCase) ||
                    heading.Equals($"Preferred {targetCode}", StringComparison.OrdinalIgnoreCase);
            });
            if (preferred < 0)
                preferred = Array.FindIndex(columns, column => Regex.IsMatch(Plain(column),
                    "^(preferred( translation| term)?|translation|target( term)?)$", RegexOptions.IgnoreCase));
            if (preferred < 1) continue;
            foreach (var row in rows.Skip(1))
            {
                var source = Plain(row[0]);
                var target = Plain(row[preferred]);
                if (source.Length > 0 && target.Length > 0) terms.TryAdd(source, target);
            }
        }
        return terms;
    }
}

internal sealed class GlossaryTerms(IReadOnlyDictionary<string, string> terms)
{
    private readonly Dictionary<(string Language, string Term), string> _defaultTranslations = [];
    private readonly Regex? _matches = terms.Count == 0 ? null : new Regex(
        string.Join("|", terms.Keys.OrderByDescending(term => term.Length).Select(TermPattern)),
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static string TermPattern(string term) =>
        (char.IsAsciiLetterOrDigit(term[0]) ? @"(?<![\p{L}\p{N}])" : "") + Regex.Escape(term) +
        (char.IsAsciiLetterOrDigit(term[^1]) ? @"(?![\p{L}\p{N}])" : "");

    private static bool NeedsSpace(char previous, char next, string target)
    {
        if (char.IsWhiteSpace(previous) || char.IsWhiteSpace(next) || char.IsPunctuation(next)) return false;
        return target is not ("ja" or "zh" or "th") && (char.IsLetterOrDigit(previous) || char.IsPunctuation(previous));
    }

    public string Translate(string original, string source, string target, Func<string, string> translate)
    {
        var matches = _matches?.Matches(original);
        if (matches is null || matches.Count == 0) return translate(original);
        if (matches.Count == 1 && matches[0].Length == original.Length) return terms[matches[0].Value];

        // Keep the sentence-level translation when the model's ordinary term can be
        // located unambiguously. Fall back to translating around the source terms.
        var sentence = translate(original);
        var replacements = new List<(Match Match, string Text)>();
        var groups = matches.Cast<Match>().GroupBy(match => match.Value, StringComparer.OrdinalIgnoreCase);
        foreach (var group in groups)
        {
            var term = group.Key;
            var key = (source, term);
            if (!_defaultTranslations.TryGetValue(key, out var candidate))
            {
                candidate = translate(term).Trim().TrimEnd('.', '。', '!', '！', '?', '？').TrimEnd();
                _defaultTranslations.Add(key, candidate);
            }
            if (candidate.Length == 0) break;
            var occurrences = Regex.Matches(sentence, TermPattern(candidate),
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            if (occurrences.Count != group.Count()) break;
            replacements.AddRange(occurrences.Cast<Match>().Select(match => (match, terms[term])));
        }

        if (replacements.Count == matches.Count)
        {
            var rewritten = new StringBuilder();
            var offset = 0;
            foreach (var (match, value) in replacements.OrderBy(item => item.Match.Index))
            {
                if (match.Index < offset) { offset = -1; break; }
                rewritten.Append(sentence, offset, match.Index - offset).Append(value);
                offset = match.Index + match.Length;
            }
            if (offset >= 0) return rewritten.Append(sentence.AsSpan(offset)).ToString();
        }

        var result = new StringBuilder();
        var position = 0;
        foreach (Match match in matches)
        {
            AppendFragment(original[position..match.Index]);
            Append(terms[match.Value]);
            position = match.Index + match.Length;
        }
        AppendFragment(original[position..]);
        return result.ToString();

        void AppendFragment(string fragment)
        {
            fragment = fragment.Trim();
            if (fragment.Length == 0) return;
            Append(fragment.Any(char.IsLetterOrDigit) ? translate(fragment) : fragment);
        }

        void Append(string value)
        {
            if (value.Length == 0) return;
            if (result.Length > 0 && NeedsSpace(result[^1], value[0], target)) result.Append(' ');
            result.Append(value);
        }
    }
}
