using System.Text.Json.Serialization;

namespace Postix.Core.Grpc;

public enum GrpcSource { reflection, protoFile, descriptorSet }

/// A saved gRPC request (RequestSpec.Grpc; such requests show "GRPC" as their method). Same JSON as the Mac's GrpcSpec.
public sealed class GrpcSpec
{
    /// "localhost:50051", "grpcs://api.bank.test" …
    public string Url { get; set; } = "";
    /// "package.Service/Method"
    public string Method { get; set; } = "";
    public GrpcSource Source { get; set; } = GrpcSource.reflection;
    public string ProtoPath { get; set; } = "";
    public List<string> ImportPaths { get; set; } = new();
    public List<KV> Metadata { get; set; } = new();
    /// The message(s), JSON. Client streaming: several messages split by a line with "---".
    public string Message { get; set; } = "{}";
    /// Accept a self-signed server certificate.
    public bool Insecure { get; set; }
    /// Deadline in seconds; 0 = none.
    public double Timeout { get; set; } = 30;

    public GrpcSpec Copy() => Json.Clone(this);

    /// The messages in `text`: one, or several split by "---" lines.
    public static List<string> Messages(string text)
    {
        var o = new List<string>();
        var cur = new List<string>();
        foreach (var line in text.Split('\n'))
        {
            if (line.Trim() == "---") { o.Add(string.Join("\n", cur)); cur.Clear(); } else cur.Add(line);
        }
        o.Add(string.Join("\n", cur));
        return o.Where(m => m.Trim().Length > 0).ToList();
    }

    static string Expand(string p) => Environment.ExpandEnvironmentVariables(p.StartsWith("~/")
        ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), p[2..]) : p);

    /// Loads the types from a file source (reflection needs the server: GrpcReflection).
    public ProtoSchema LoadSchema()
    {
        switch (Source)
        {
            case GrpcSource.protoFile:
            {
                if (ProtoPath.Length == 0) throw new GrpcException("Choose a .proto file");
                var p = Expand(ProtoPath);
                if (!File.Exists(p)) throw new GrpcException($"Can't find {ProtoPath}");
                return ProtoParser.Load(p, ImportPaths.Select(Expand));
            }
            case GrpcSource.descriptorSet:
            {
                if (ProtoPath.Length == 0) throw new GrpcException("Choose a descriptor set (.pb / .protoset)");
                byte[] d;
                try { d = File.ReadAllBytes(Expand(ProtoPath)); } catch { throw new GrpcException($"Can't read {ProtoPath}"); }
                return ProtoDescriptors.FromDescriptorSet(d);
            }
            default: throw new GrpcException("Reflection loads from the server");
        }
    }
}

/// One finished or running gRPC call, as the response pane shows it.
public sealed class GrpcExchange
{
    public sealed record Item(bool Outgoing, string Json, int Bytes)
    {
        public DateTime Date { get; } = DateTime.Now;
    }
    public string Method = "";
    public DateTime Started = DateTime.Now;
    public List<Item> Items = new();
    public List<(string Name, string Value)> Headers = new();
    public List<(string Name, string Value)> Trailers = new();
    public int? StatusCode;
    public string StatusMessage = "";
    public double? DurationMs;
    /// Failed before the call (address, types, JSON, offline…).
    public string? Error;
    [JsonIgnore] public string? StatusName => StatusCode is { } c ? Grpc.StatusName(c) : null;
}
