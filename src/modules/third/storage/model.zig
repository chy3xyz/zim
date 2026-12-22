pub const ObjectStorageConfig = struct {
    endpoint: []const u8,
    access_key: []const u8,
    secret_key: []const u8,
    bucket: []const u8,
    region: []const u8,
    use_ssl: bool,
    /// true: `scheme://host/bucket/key` (RustFS/custom endpoints, default).
    /// false: `scheme://bucket.host/key` (AWS S3 virtual-host style).
    force_path_style: bool = true,
    /// Optional client-reachable `host[:port]`. When set, presigned URLs are
    /// signed for and point at this host instead of `endpoint`.
    public_endpoint: []const u8 = "",
};
