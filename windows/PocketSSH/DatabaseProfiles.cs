using System.Text.Json.Nodes;

namespace PocketSSH;

internal static class DatabaseProfiles
{
    internal static JsonObject Copy(JsonObject source, string id, string name)
    {
        var copy = source.DeepClone().AsObject();
        copy["id"] = id;
        copy["name"] = name;
        copy.Remove("password");
        copy.Remove("modified");
        return copy;
    }

    internal static bool Uses(JsonObject profile, string hostId) =>
        string.Equals(profile["sshHostID"]?.ToString(), hostId, StringComparison.OrdinalIgnoreCase);

    // Keep originals intact so a failed vault write can restore the entire list.
    internal static List<JsonObject> Rebind(IEnumerable<JsonObject> profiles, string from, string to, double now)
    {
        if (string.IsNullOrWhiteSpace(to) || string.Equals(from, to, StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException(nameof(to));
        return profiles.Select(profile =>
        {
            if (!Uses(profile, from)) return profile;
            var changed = profile.DeepClone().AsObject();
            changed["sshHostID"] = to;
            changed["modified"] = now;
            return changed;
        }).ToList();
    }
}
