import Testing

@Suite("Folder tree")
struct FolderTreeTests {
    /// "title(child,child)" for each node, in display order.
    private func shape(_ nodes: [FolderTree.Node]) -> String {
        nodes.map { $0.children.isEmpty ? $0.title : "\($0.title)(\(shape($0.children)))" }
            .joined(separator: ",")
    }

    @Test func sameLeafNamesStayUnderTheirShows() {
        let tree = FolderTree(dirs: [
            "/data/TV/X-Files/Season 1", "/data/TV/Twin Peaks/Season 1", "/data/movies",
        ])
        #expect(shape(tree.roots) == "movies,TV(Twin Peaks/Season 1,X-Files/Season 1)")
    }

    @Test func chainsStayOneRowUntilTheyBranch() {
        let tree = FolderTree(dirs: ["/d/TV/X-Files/Season 10", "/d/TV/X-Files/Season 2", "/d/movies"])
        #expect(shape(tree.roots) == "movies,TV/X-Files(Season 2,Season 10)")
        #expect(tree.paths == ["/d/movies", "/d/TV/X-Files", "/d/TV/X-Files/Season 2", "/d/TV/X-Files/Season 10"])
    }

    @Test func theSharedDirShowsOnlyWhenItHoldsTorrents() {
        #expect(shape(FolderTree(dirs: ["/a/b/x", "/a/b/y"]).roots) == "x,y")
        #expect(shape(FolderTree(dirs: ["/a/b", "/a/b/x"]).roots) == "b(x)")
        #expect(shape(FolderTree(dirs: ["/a/b/only"]).roots) == "only")
        #expect(shape(FolderTree(dirs: ["/data/x", "/mnt/y"]).roots) == "data/x,mnt/y")
        #expect(shape(FolderTree(dirs: ["/", "/a"]).roots) == "/(a)")
        #expect(shape(FolderTree(dirs: []).roots) == "")
    }

    @Test func prefixesStopAtSlashes() {
        #expect(shape(FolderTree(dirs: ["/tv", "/tv2", "/tv/a"]).roots) == "tv(a),tv2")
        #expect(FolderTree.path("/tv/a", isWithin: ["/tv"]))
        #expect(!FolderTree.path("/tv2", isWithin: ["/tv"]))
        #expect(!FolderTree.path("/tv", isWithin: ["/tv/a"]))
    }

    @Test func resolveFollowsWhatIsLeftOfASelection() {
        let tree = FolderTree(dirs: ["/d/tv/x/1", "/d/tv/x/2", "/d/movies"])
        #expect(tree.resolve(["/d/tv", "/d/movies"]) == ["/d/tv/x", "/d/movies"])
        #expect(tree.resolve(["/d/music"]) == [])
        // Covers the hidden shared dir, so nothing is left to narrow.
        #expect(tree.resolve(["/d", "/d/movies"]) == [])
    }

    @Test func outsideLeavesOutSubtreesAndAncestors() {
        let tree = FolderTree(dirs: ["/d/tv", "/d/tv/x", "/d/tv/y", "/d/movies"])
        #expect(tree.outside(["/d/tv/x"]) == ["/d/tv/y", "/d/movies"])
        #expect(tree.outside(["/d/tv"]) == ["/d/movies"])
        #expect(tree.outside(["/d/movies"]) == ["/d/tv"])
    }
}
