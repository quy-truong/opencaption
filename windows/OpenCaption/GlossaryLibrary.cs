using System.IO;
using System.Text.Json;

namespace OpenCaption;

internal sealed record GlossaryFile(Guid Id, string Name, string Markdown)
{
    public override string ToString() => Name;
}

internal sealed class GlossaryLibrary
{
    private static readonly string StorePath = Path.Combine(Whisper.DataDirectory, "glossaries.json");
    private State _state = new([], null);

    public IReadOnlyList<GlossaryFile> Files => _state.Files;
    public GlossaryFile? Active => Files.FirstOrDefault(file => file.Id == _state.ActiveId);

    public void Reload()
    {
        if (!File.Exists(StorePath))
        {
            _state = new([], null);
            return;
        }
        using var stream = File.OpenRead(StorePath);
        _state = JsonSerializer.Deserialize<State>(stream) ??
            throw new InvalidDataException("The glossary library is empty or invalid.");
    }

    public GlossaryFile NewFile()
    {
        var name = "New Glossary.md";
        for (var suffix = 2; Files.Any(file => file.Name.Equals(name, StringComparison.OrdinalIgnoreCase)); suffix++)
            name = $"New Glossary {suffix}.md";
        return new(Guid.NewGuid(), name, "");
    }

    public GlossaryFile Save(GlossaryFile file)
    {
        var name = file.Name.Trim();
        if (name.Length == 0) throw new InvalidDataException("Enter a file name.");
        if (!name.EndsWith(".md", StringComparison.OrdinalIgnoreCase)) name += ".md";
        if (Files.Any(other => other.Id != file.Id && other.Name.Equals(name, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException("A glossary with this file name already exists.");
        file = file with { Name = name };
        Commit(new(Files.Where(other => other.Id != file.Id).Append(file)
            .OrderBy(other => other.Name, StringComparer.CurrentCultureIgnoreCase).ToArray(), _state.ActiveId));
        return file;
    }

    public void Remove(Guid id) => Commit(new(Files.Where(file => file.Id != id).ToArray(),
        _state.ActiveId == id ? null : _state.ActiveId));

    public void ToggleActive(Guid id)
    {
        if (Files.Any(file => file.Id == id))
            Commit(_state with { ActiveId = _state.ActiveId == id ? null : id });
    }

    private void Commit(State state)
    {
        Directory.CreateDirectory(Whisper.DataDirectory);
        var temporary = StorePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(temporary, JsonSerializer.Serialize(state));
            File.Move(temporary, StorePath, overwrite: true);
            _state = state;
        }
        finally { File.Delete(temporary); }
    }

    private sealed record State(GlossaryFile[] Files, Guid? ActiveId);
}
