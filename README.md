# Create pull request

A composite GitHub Action that commits the changes in the working tree to one
fixed branch and keeps a single pull request for it up to date, instead of
opening a new pull request for every change. It uses only `git` and the `gh` CLI
that are preinstalled on GitHub-hosted runners.

## Behaviour

- **One pull request per branch, kept up to date.** Use the same `branch` on
  every run (no version in the name). When the result changes, the branch is
  force-pushed and the open pull request's title and body are updated, instead
  of opening another pull request.
- **No needless pushes.** If the open pull request already has the result, and
  the base branch's version of the changed files is the one it was built on,
  nothing is pushed, so CI does not rerun on every scheduled run. If the base
  branch changed those files, the branch is rebuilt so it does not conflict.
- **Obsolete pull requests are closed.** If the working tree has no changes
  (the base branch already has them), the open pull request is closed with a
  comment and its branch deleted. Run the action on every check, not only when
  there is an update, so that it can do this.
- **No pull request for a result the base branch already has.** Just before
  pushing, the newest commit of the base branch is checked as well. If it got
  the result while the run was working (e.g. the previous pull request was
  merged meanwhile), nothing is pushed and no pull request is opened.
- **Declined results are not offered again.** If somebody else closed the last
  pull request without merging it, the same change is not proposed again; a
  different change opens a new pull request.
- **Other people's commits are never overwritten.** If the branch contains a
  non-merge commit by someone other than the commit user, the action fails
  instead of force-pushing. Merge commits (the "Update branch" button) are fine.
  Every push uses `--force-with-lease` against the commit the run saw.
- **Tracked files only.** By default the action runs `git add --update`, so only
  modifications to files that already exist in the repository are committed.
  Pass `files` to commit only certain files.
- **Token handling.** The token is supplied to git through a credential helper
  that reads it from the environment. It never appears in a command line, a URL
  or the log.
- **Labels are best effort** and only added when the pull request is created.

## Migrating from v1

v1 opened a new pull request for every new branch and did nothing if a pull
request for the branch already existed, so callers put the version in the
branch name. v2 keeps one pull request per branch:

1. Use a fixed branch name, e.g. `bot/update-python` instead of
   `chore/update-python/${{ steps.latest.outputs.version }}`. It must not be a
   prefix of existing branches (`a/b` cannot exist next to `a/b/c`).
2. Run the action whenever the job checks for an update (drop the
   `if: ... update == 'true'` condition), so that it can close a pull request
   that is no longer needed. A step that closes superseded pull requests is no
   longer needed.
3. With a GitHub App token, set `commit-user-name` (`<app-slug>[bot]`) and
   `commit-user-id`: the action needs them to recognise its own pull requests.
4. Close any open pull requests from the old per-version branches once.

## Requirements

The calling job must:

1. Check out the repository, preferably with `persist-credentials: false`.
2. Modify the files it wants in the pull request before calling this action.
3. Grant these permissions:

   ```yaml
   permissions:
     contents: write
     pull-requests: write
   ```

4. If the token is the default `GITHUB_TOKEN`, the repository setting
   **Settings → Actions → General → Allow GitHub Actions to create and approve
   pull requests** must be enabled.

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `github-token` | yes | | Token that can push the branch and create, edit and close pull requests in this repository. |
| `branch` | yes | | The one branch the pull request is made from; the same on every run. Overwritten on every change. Validated against `^[A-Za-z0-9][A-Za-z0-9._/+-]*$` and `git check-ref-format`. |
| `title` | yes | | Title of the pull request. Updated on every change. |
| `body` | no | `""` | Body of the pull request. The changed lines of each file are appended, under the name of the file. Updated on every change. |
| `files` | no | all tracked changes | Files to commit, one per line. |
| `commit-message` | no | the title | Commit message. |
| `base-branch` | no | `github.ref_name` | Branch the pull request targets. |
| `labels` | no | `""` | Comma-separated labels added when the pull request is created. |
| `commit-user-name` | no | `github-actions[bot]` | Login of the account the commit is attributed to (`<app-slug>[bot]` for a GitHub App). Should be the account the token belongs to. |
| `commit-user-id` | no | `41898282` | Numeric user ID of that account. The default is the ID of `github-actions[bot]` on github.com. Look it up with `gh api users/<login> --jq .id` (for an app: `gh api "users/<app-slug>[bot]" --jq .id`). It is used to build the commit email `<id>+<login>@users.noreply.github.com`, which links the commit to the account. |

## Outputs

| Output | Description |
|---|---|
| `result` | `created`, `updated`, `unchanged` (the open pull request already has this result), `declined`, `closed` (nothing to change any more, the open pull request was closed) or `up-to-date`. |
| `created` | `true` if this run created a pull request, otherwise `false`. |
| `pull-request-url` | URL of the pull request that was created, updated or closed (empty otherwise). |

## Usage

```yaml
name: Bump something

on:
  schedule:
    - cron: "0 6 * * 1"
  workflow_dispatch:

permissions:
  contents: write
  pull-requests: write

jobs:
  bump:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          persist-credentials: false

      - name: Change a file
        run: echo "2.0.0" > VERSION

      - name: Create pull request
        id: pr
        uses: OWNER/REPO/create-pull-request@v2
        with:
          github-token: ${{ secrets.GITHUB_TOKEN }}
          branch: bot/bump-version
          title: "chore: bump to 2.0.0"
          body: "Bumps the version to 2.0.0."
          labels: dependencies

      - name: Show result
        run: echo "result=${{ steps.pr.outputs.result }} url=${{ steps.pr.outputs.pull-request-url }}"
```

Replace `OWNER/REPO` with the repository that hosts this action and pin a tag or
commit SHA. A relative path such as `./create-pull-request` only works when the
workflow runs in the same repository as the action.

## Notes

- Pull requests created with the default `GITHUB_TOKEN` do not trigger other
  workflows (for example your CI checks). To have checks run on the pull
  request, pass a personal access token or a GitHub App token as `github-token`.
- If you use a GitHub App token, set `commit-user-name` to `<app-slug>[bot]` and
  `commit-user-id` to that bot's user ID so commits are attributed to the app.
