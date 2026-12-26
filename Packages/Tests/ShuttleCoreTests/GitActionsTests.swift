import ShuttleCore
import Testing

/// The outputs are what git 2 printed for these commands. See docs/notes/implementation-notes.md#git-in-the-work-line
@Suite struct GitActionsTests {
    private static func actions(_ command: String, _ output: String? = nil, succeeded: Bool = true) -> [GitAction] {
        GitActions.find(in: command, output: output, succeeded: succeeded)
    }

    private static let committed = "[main 3bc99e8] Fix the header\n 1 file changed, 1 insertion(+)"
    private static let nothing = "On branch main\nnothing to commit, working tree clean"

    // MARK: - What git printed

    @Test func aCommitIsKnownByItsLine() {
        #expect(Self.actions("git commit -m 'Fix the header'", Self.committed) == [.committed])
        #expect(Self.actions("git commit --allow-empty -m root", "[main (root-commit) 3bc99e8] root") == [.committed])
        #expect(Self.actions("git commit -m x", "[detached HEAD 3bc99e8] x") == [.committed])
        #expect(Self.actions("git cherry-pick e18f756", "[main 3bc99e8] Fix\n Date: today") == [.committed])
    }

    @Test func aPushNamesTheBranchItWentTo() {
        #expect(Self.actions("git push", "To ../gr\n   3bc99e8..1084c55  main -> main") == [.pushed(to: "main")])
        #expect(Self.actions("git push -u origin main", "To ../gr\n * [new branch]      main -> main\n"
            + "branch 'main' set up to track 'origin/main'.") == [.pushed(to: "main")])
        #expect(Self.actions("git push origin main:refs/heads/feature/x",
                             "To ../gr\n * [new branch]      main -> feature/x") == [.pushed(to: "feature/x")])
        #expect(Self.actions("git push --force", "To ../gr\n + 3bc99e8...1084c55 main -> main (forced update)")
            == [.pushed(to: "main")])
        #expect(Self.actions("git push 2>&1 | tail -1", "   3bc99e8..1084c55  main -> main") == [.pushed(to: "main")])
    }

    @Test func aMergeNamesWhatWasMerged() {
        #expect(Self.actions("git merge side", "Updating 1084c55..0976a02\nFast-forward") == [.merged("side")])
        #expect(Self.actions("git merge --no-ff side -m 'Merge it'", "Merge made by the 'ort' strategy.")
            == [.merged("side")])
        #expect(Self.actions("git merge -m msg $BRANCH", "Merge made by the 'ort' strategy.") == [.merged(nil)])
    }

    @Test func severalInOneCommandKeepTheirOrder() {
        #expect(Self.actions("git merge side && git commit -am x && git push origin main",
                             "Updating 1084c55..0976a02\nFast-forward\n\(Self.committed)\n"
                                 + "To ../gr\n   3bc99e8..1084c55  main -> main")
            == [.merged("side"), .committed, .pushed(to: "main")])
        #expect(Self.actions("for f in a b; do git commit -m $f $f; done", "[main 3bc99e8] a\n[main 1084c55] b")
            == [.committed, .committed])
    }

    // MARK: - Nothing happened

    @Test func aCommandThatDidNothingIsNoAction() {
        #expect(Self.actions("git commit -m x; git status", Self.nothing) == [])
        #expect(Self.actions("git commit -q -m x; git log -1", Self.nothing + "\n3bc99e8 root") == [])
        #expect(Self.actions("git commit -q -m x", "nothing added to commit but untracked files present",
                             succeeded: false) == [])
        #expect(Self.actions("git push origin main; echo end", "Everything up-to-date\nend") == [])
        #expect(Self.actions("git merge side", "Already up to date.") == [])
        #expect(Self.actions("git push origin nope", "error: src refspec nope does not match any", succeeded: false) == [])
        #expect(Self.actions("git push", "To ../gr\n ! [rejected]        main -> main (fetch first)", succeeded: false)
            == [])
        #expect(Self.actions("git merge side", "CONFLICT (add/add): Merge conflict in a", succeeded: false) == [])
    }

    @Test func otherGitCommandsAreNoAction() {
        #expect(Self.actions("git status && git log --oneline", "3bc99e8 git commit and git push") == [])
        #expect(Self.actions("git push --dry-run", "To ../gr\n   3bc99e8..1084c55  main -> main") == [])
        #expect(Self.actions("git push origin --delete dev", "To ../gr\n - [deleted]         dev") == [])
        #expect(Self.actions("git commit -q --dry-run") == [])
        #expect(Self.actions("git merge --abort") == [])
        #expect(Self.actions("git merge -q --squash side") == [])
        #expect(Self.actions("git fetch; git push", "From ../gr\n   3bc99e8..1084c55  main -> origin/main\n"
            + "Everything up-to-date") == [])
    }

    @Test func wordsAboutGitAreNotCommands() {
        #expect(Self.actions("echo 'git commit -q -m x'") == [])
        #expect(Self.actions("grep -rn \"git push -q\" .") == [])
        #expect(Self.actions("cat > notes.md <<'EOF'\nIt's done:\ngit push -q origin main\nEOF") == [])
        #expect(Self.actions("echo hi # then git push -q") == [])
        #expect(Self.actions("digit commit -q; ./git-push") == [])
    }

    // MARK: - Quiet commands

    @Test func aQuietCommandCountsWhenNothingSaysItFailed() {
        #expect(Self.actions("git commit -q -m x") == [.committed])
        #expect(Self.actions("git commit -qm x", "") == [.committed])
        #expect(Self.actions("git commit --quiet -am x\ngit log --oneline -1", "3bc99e8 x") == [.committed])
        #expect(Self.actions("git push -q origin main") == [.pushed(to: "main")])
        #expect(Self.actions("git push -q origin HEAD:refs/heads/dev") == [.pushed(to: "dev")])
        #expect(Self.actions("git push -q") == [.pushed(to: nil)])
        #expect(Self.actions("git push -q origin HEAD") == [.pushed(to: nil)])
        #expect(Self.actions("git merge -q side") == [.merged("side")])
        #expect(Self.actions("git commit -m x | tail -1", " 1 file changed, 1 insertion(+)") == [.committed])
    }

    @Test func aMessageInAHeredocHidesNothingThatFollows() {
        let command = """
            cd "/tmp/My App" && git add -A && git commit -q -m "$(cat <<'EOF'
            Don't push "yet"; git merge side

            It's (almost) done
            EOF
            )" && git push -q origin main; git log --oneline -1
            """
        #expect(Self.actions(command, "3bc99e8 Don't push") == [.committed, .pushed(to: "main")])
        let file = "git commit -q -F - <<'EOF'\nIt's done; git push -q\nEOF\ngit log --oneline -1"
        #expect(Self.actions(file, "3bc99e8 It's done") == [.committed])
    }

    @Test func aStatusAfterwardsDoesNotDenyTheCommit() {
        #expect(Self.actions("git commit -q -m x; git status", Self.nothing) == [.committed])
        #expect(Self.actions("git commit -q -m x; git status", Self.nothing + "\n" + Self.nothing) == [])
        #expect(Self.actions("git commit -q -m x; git status --short", Self.nothing) == [])
    }

    @Test func aQuietCommitBesideALoudOneCountsToo() {
        #expect(Self.actions("git commit -q -m a a; git commit -m b b", "[main 1084c55] b") == [.committed, .committed])
    }

    @Test func aQuietCommandThatMayNotHaveRunIsNoAction() {
        #expect(Self.actions("git diff --cached --quiet || git commit -q -m x") == [])
        #expect(Self.actions("npm test && git commit -q -m x; git log -1", "1 failing") == [])
        #expect(Self.actions("if [ -n \"$X\" ]; then git push -q; fi") == [])
        #expect(Self.actions("git push -q 2>/dev/null; echo end", "end") == [])
        #expect(Self.actions("git commit -q -m x", "husky - pre-commit hook exited with code 1", succeeded: false) == [])
    }

    @Test func aQuietCommandAfterStepsThatSeldomFailCounts() {
        #expect(Self.actions("git diff --stat | tail -3 && sed -i '' s/a/b/ x && git commit -qam x; git log -1", " x | 2")
            == [.committed])
        #expect(Self.actions("git diff --cached --quiet && git push -q; git log -1") == [])
        #expect(Self.actions("grep -q x a.txt && git commit -qam x; git log -1") == [])
    }

    @Test func aQuietCommandWhoseFailureWouldShowCounts() {
        #expect(Self.actions("npm test && git commit -q -m x", "all passed") == [.committed])
        #expect(Self.actions("git push -q origin main 2>/dev/null && echo ok", "ok") == [.pushed(to: "main")])
    }

    @Test func aCommitStandsWhenThePushAfterItFails() {
        #expect(Self.actions("git commit -m x && git push", Self.committed + "\nerror: failed to push some refs to '../gr'",
                             succeeded: false) == [.committed])
        #expect(Self.actions("git commit -q -m x && git push -q", "error: failed to push some refs to '../gr'",
                             succeeded: false) == [.committed])
    }

    @Test func optionsBeforeTheSubcommandAreSkipped() {
        #expect(Self.actions("git -C '/tmp/My App' -c user.name=x commit -q -m x") == [.committed])
        #expect(Self.actions("GIT_EDITOR=true git --no-pager push -q origin main") == [.pushed(to: "main")])
        #expect(Self.actions("/usr/bin/git push -q origin main") == [.pushed(to: "main")])
    }

    @Test func aBackslashAtTheEndOfALineContinuesIt() {
        #expect(Self.actions("git add x && \\\n  git commit \\\n  -m Save", Self.committed) == [.committed])
        #expect(Self.actions("git push -q \\\n  origin main") == [.pushed(to: "main")])
    }

    @Test func brokenShellTextIsRead() {
        for command in ["git commit -q -m \"open", "git commit -q -m $(", "git commit -q <<EOF\nx", "git", "git -C", "git push -q >"] {
            _ = Self.actions(command)
        }
    }
}
