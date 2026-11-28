using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace TaskPanel;

internal sealed record TaskRow(string Id, string Title, string? Parent, string Position, bool Done, string Notes, bool Hidden)
{
    internal static TaskRow Read(JsonElement item)
    {
        string? Get(string key) => item.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
        return new(Get("id")!, Get("title") ?? "", Get("parent"), Get("position") ?? "",
            Get("status") == "completed", Get("notes") ?? "",
            item.TryGetProperty("hidden", out var hidden) && hidden.ValueKind == JsonValueKind.True);
    }
}

internal sealed class GoogleTasks
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(25) };
    private static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TaskPanel");
    private static readonly string ClientPath = Path.Combine(Folder, "google-client.json");
    private static readonly string TokenPath = Path.Combine(Folder, "refresh-token.bin");
    private string? accessToken;
    private DateTimeOffset accessExpiry;

    public bool HasLogin => File.Exists(TokenPath);
    public bool HasClient => File.Exists(ClientPath);

    public void ImportClient(string path)
    {
        var data = File.ReadAllBytes(path);
        _ = ParseClient(data);
        Directory.CreateDirectory(Folder);
        File.WriteAllBytes(ClientPath, data);
    }

    private static (string Id, string Secret) ParseClient(byte[] data)
    {
        using var doc = JsonDocument.Parse(data);
        if (doc.RootElement.TryGetProperty("installed", out var installed)
            && installed.TryGetProperty("client_id", out var id)
            && installed.TryGetProperty("client_secret", out var secret)
            && id.GetString() is { } identifier
            && identifier.EndsWith(".apps.googleusercontent.com", StringComparison.Ordinal)
            && secret.GetString() is { Length: > 0 } value)
            return (identifier, value);
        throw new InvalidOperationException("Choose a Google OAuth client JSON created for Desktop app.");
    }

    private (string Id, string Secret) Client() => ParseClient(File.ReadAllBytes(ClientPath));
    private static string Query(IEnumerable<KeyValuePair<string, string>> fields) =>
        string.Join("&", fields.Select(p => Uri.EscapeDataString(p.Key) + "=" + Uri.EscapeDataString(p.Value)));
    private static string B64(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    public async Task Login()
    {
        var client = Client();
        var verifier = B64(RandomNumberGenerator.GetBytes(48));
        var state = B64(RandomNumberGenerator.GetBytes(32));
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var redirect = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}/";
        var query = Query(new Dictionary<string, string> {
            ["client_id"] = client.Id, ["redirect_uri"] = redirect, ["response_type"] = "code",
            ["scope"] = "https://www.googleapis.com/auth/tasks", ["access_type"] = "offline",
            ["prompt"] = "consent", ["state"] = state,
            ["code_challenge"] = B64(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))), ["code_challenge_method"] = "S256"
        });
        Process.Start(new ProcessStartInfo("https://accounts.google.com/o/oauth2/v2/auth?" + query) { UseShellExecute = true });

        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(3));
        while (true)
        {
            using var connection = await listener.AcceptTcpClientAsync(timeout.Token);
            await using var stream = connection.GetStream();
            using var reader = new StreamReader(stream, Encoding.ASCII, leaveOpen: true);
            string? line;
            using (var readTimeout = CancellationTokenSource.CreateLinkedTokenSource(timeout.Token))
            {
                readTimeout.CancelAfter(TimeSpan.FromSeconds(8));
                try { line = await reader.ReadLineAsync(readTimeout.Token); }
                catch (OperationCanceledException) when (!timeout.IsCancellationRequested) { continue; }
            }
            var parts = line?.Split(' ');
            if (parts is not { Length: 3 } || parts[0] != "GET" || !parts[1].StartsWith("/?", StringComparison.Ordinal))
                continue;
            var callback = new Uri(redirect + parts[1][1..]);
            var args = System.Web.HttpUtility.ParseQueryString(callback.Query);
            if (args["state"] != state) continue;

            bool ok = !string.IsNullOrEmpty(args["code"]);
            var body = Encoding.UTF8.GetBytes(ok ? "Return to TaskPanel to finish connecting." : "Sign-in was cancelled. Return to TaskPanel.");
            await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n"), timeout.Token);
            await stream.WriteAsync(body, timeout.Token);
            if (!ok) throw new InvalidOperationException("Google sign-in was cancelled.");
            await Exchange(new() {
                ["grant_type"] = "authorization_code", ["code"] = args["code"]!,
                ["redirect_uri"] = redirect, ["code_verifier"] = verifier
            }, true);
            return;
        }
    }

    private async Task Exchange(Dictionary<string, string> fields, bool requireRefresh)
    {
        var client = Client();
        fields["client_id"] = client.Id;
        fields["client_secret"] = client.Secret;
        using var response = await Http.PostAsync("https://oauth2.googleapis.com/token", new FormUrlEncodedContent(fields));
        using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        if (!response.IsSuccessStatusCode)
        {
            if (doc.RootElement.TryGetProperty("error", out var error) && error.GetString() == "invalid_grant")
            {
                Disconnect();
                throw new InvalidOperationException("Google authorization expired or was revoked. Sign in again.");
            }
            throw new InvalidOperationException($"Google sign-in failed (HTTP {(int)response.StatusCode}). Check the Desktop client configuration.");
        }
        if (doc.RootElement.TryGetProperty("refresh_token", out var refresh))
        {
            var encrypted = ProtectedData.Protect(Encoding.UTF8.GetBytes(refresh.GetString()!), null, DataProtectionScope.CurrentUser);
            File.WriteAllBytes(TokenPath + ".tmp", encrypted);
            File.Move(TokenPath + ".tmp", TokenPath, true);
        }
        else if (requireRefresh) throw new InvalidOperationException("Google did not return a refresh token. Try signing in again.");
        accessToken = doc.RootElement.GetProperty("access_token").GetString();
        accessExpiry = DateTimeOffset.UtcNow.AddSeconds(doc.RootElement.GetProperty("expires_in").GetInt32() - 60);
    }

    public void Disconnect()
    {
        File.Delete(TokenPath);
        accessToken = null;
        accessExpiry = default;
    }

    private async Task<JsonElement> Request(string path, HttpMethod method, object? body = null)
    {
        if (accessToken is null || DateTimeOffset.UtcNow >= accessExpiry)
        {
            var encrypted = File.ReadAllBytes(TokenPath);
            var refresh = ProtectedData.Unprotect(encrypted, null, DataProtectionScope.CurrentUser);
            await Exchange(new() { ["grant_type"] = "refresh_token", ["refresh_token"] = Encoding.UTF8.GetString(refresh) }, false);
        }
        using var request = new HttpRequestMessage(method, "https://tasks.googleapis.com/tasks/v1/" + path);
        request.Headers.Authorization = new("Bearer", accessToken);
        if (body is not null) request.Content = JsonContent.Create(body);
        using var response = await Http.SendAsync(request);
        if (!response.IsSuccessStatusCode)
        {
            if (response.StatusCode == HttpStatusCode.Unauthorized) accessExpiry = default;
            throw new InvalidOperationException($"Google Tasks returned HTTP {(int)response.StatusCode}. Refresh and try again.");
        }
        var result = await response.Content.ReadAsStringAsync();
        if (string.IsNullOrEmpty(result)) return default;
        using var json = JsonDocument.Parse(result);
        return json.RootElement.Clone();
    }

    private async Task<List<TaskRow>> Pages(string path)
    {
        var result = new List<TaskRow>();
        var visited = new HashSet<string>();
        string? token = null;
        do
        {
            var page = await Request(path + (token is null ? "" : "&pageToken=" + Uri.EscapeDataString(token)), HttpMethod.Get);
            if (page.TryGetProperty("items", out var items)) result.AddRange(items.EnumerateArray().Select(TaskRow.Read));
            token = page.TryGetProperty("nextPageToken", out var next) ? next.GetString() : null;
            if (!string.IsNullOrEmpty(token) && !visited.Add(token))
                throw new InvalidOperationException("Google returned a repeated page. Refresh the list.");
        } while (!string.IsNullOrEmpty(token));
        return result;
    }

    private static string Tasks(string list) => "lists/" + Uri.EscapeDataString(list) + "/tasks";
    public Task<List<TaskRow>> Lists() => Pages("users/@me/lists?maxResults=100");
    public Task<List<TaskRow>> List(string id) => Pages(Tasks(id) + "?maxResults=100&showHidden=true&showCompleted=true");
    public Task Add(string list, string title, string? parent) => Request(Tasks(list) + Args(parent, null), HttpMethod.Post, new { title });
    public Task Toggle(string list, TaskRow task) => Request(Tasks(list) + "/" + Uri.EscapeDataString(task.Id), HttpMethod.Patch,
        new { status = task.Done ? "needsAction" : "completed", completed = task.Done ? null : DateTimeOffset.UtcNow.ToString("O") });
    public Task Move(string list, TaskRow task, string? previous) => Request(
        Tasks(list) + "/" + Uri.EscapeDataString(task.Id) + "/move" + Args(task.Parent, previous), HttpMethod.Post);

    private static string Args(string? parent, string? previous)
    {
        var fields = new Dictionary<string, string>();
        if (parent is not null) fields["parent"] = parent;
        if (previous is not null) fields["previous"] = previous;
        return fields.Count == 0 ? "" : "?" + Query(fields);
    }
}

internal static class TaskOrder
{
    internal static (bool CanMove, string? Previous) Move(IReadOnlyCollection<TaskRow> tasks, TaskRow source, TaskRow target)
    {
        if (source.Id == target.Id || source.Parent != target.Parent || source.Hidden || target.Hidden) return (false, null);
        var ids = tasks.Where(t => t.Parent == source.Parent && !t.Hidden)
            .OrderBy(t => t.Position, StringComparer.Ordinal).Select(t => t.Id).ToList();
        int from = ids.IndexOf(source.Id), to = ids.IndexOf(target.Id);
        if (from < 0 || to < 0) return (false, null);
        ids.RemoveAt(from);
        ids.Insert(to, source.Id);
        return (true, to == 0 ? null : ids[to - 1]);
    }
}
