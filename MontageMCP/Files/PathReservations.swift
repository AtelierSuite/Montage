/// The paths files are being saved to, so two calls can't both find nothing at one and save there.
@MainActor
final class PathReservations {
    private var paths: Set<String> = []

    func reserving<T>(_ path: String, _ body: () async throws -> T) async throws -> T {
        // Most drives take names that differ only in case for the same one.
        let key = path.decomposedStringWithCanonicalMapping.lowercased()
        guard paths.insert(key).inserted else { throw ToolError("Something else is being saved to \(path). Choose another name.") }
        defer { paths.remove(key) }
        return try await body()
    }
}
