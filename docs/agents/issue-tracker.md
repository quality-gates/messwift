# GitHub Issues

Publish issues and specs in [quality-gates/messwift](https://github.com/quality-gates/messwift/issues). Run `gh` from this clone.

Before creating the first issue in a session, run `gh repo view --json nameWithOwner`. If the result differs from `quality-gates/messwift`, specify `--repo quality-gates/messwift` on issue commands.

## Work with issues

Replace `NUMBER` with the issue number and `LABEL` with a [triage label](triage-labels.md).

- Create an issue with `gh issue create --title "Title" --body-file -`. Pass the body on standard input.
- List open issues with `gh issue list --state open`. Add `--label LABEL` to filter the list.
- Fetch a ticket with `gh issue view NUMBER --json number,title,body,labels,comments`.
- Apply a label with `gh issue edit NUMBER --add-label LABEL`. Use `--remove-label LABEL` to remove it.
- Post a comment with `gh issue comment NUMBER --body "Explanation"`.
- To close an issue, post the reason first. Then run `gh issue close NUMBER`.

## Link related issues

Use GitHub sub-issues for parent and child relationships. Use issue dependencies for blockers. Start work when all blockers are closed.

If those features are unavailable, add `Part of #123` or `Blocked by: #123, #456` at the top of the child issue. Replace the example numbers with the actual issue numbers.

## Pull requests as a triage surface

**PRs as a request surface: no.**
