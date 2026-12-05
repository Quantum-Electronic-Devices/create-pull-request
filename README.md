# Create pull request

A composite GitHub Action that commits the changes made to tracked files in the
working tree to a new branch and opens a pull request. It uses only `git`, `jq`
and the `gh` CLI that are preinstalled on GitHub-hosted runners.

## Behaviour

- **Idempotent.** If a pull request for the branch already exists in any state
  (open, merged or declined), the action does nothing. Because of this, include
  something unique in the branch name, such as the new version number.
- **Tracked files only.** The action runs `git add --update`, so only
  modifications to files that already exist in the repository are committed.
  New, untracked files are never added.
- **No changes, no PR.** If the working tree has no changes to tracked files,
  the action logs a warning and exits successfully.
- **Signed commits.** The commit is created through the GitHub API instead of
  `git commit` and `git push`. With `GITHUB_TOKEN` or a GitHub App token GitHub
  signs it, so it shows as **Verified**, and it is authored by the account of
  the token (e.g. `github-actions[bot]`). With a personal access token the
  commit is authored by that user but not signed. The commit's parent is the
  checked out commit, which must therefore exist on GitHub.
- **Leftover branches are replaced.** If the branch exists but has no pull
  request (for example from a half-finished earlier run), it is rebuilt from the
  current checkout. Just before it is replaced, the action checks that the
  branch has not moved since it was first looked up, so a push by someone else
  in the meantime is not overwritten.
- **Clean failure.** If the branch was pushed but the pull request could not be
  created, the branch is deleted again.
- **Token handling.** The token is only used by the `gh` CLI, which reads it
  from the environment. It never appears in a command line, a URL or the log,
  and git needs no credentials.
- **Submodules.** Changes to submodule pointers are not supported and stop the
  run with an error.
- **Labels are best effort.** A label that cannot be added (for example because
  it does not exist) only produces a warning and does not undo the pull request.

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
| `github-token` | yes | | Token that can push a branch and create a pull request in this repository. |
| `branch` | yes | | Name of the branch to create. Must be unique per change (see above). Validated against `^[A-Za-z0-9][A-Za-z0-9._/+-]*$` and `git check-ref-format`. |
| `title` | yes | | Title of the pull request. |
| `body` | no | `""` | Body of the pull request. |
| `commit-message` | no | the title | Commit message. |
| `base-branch` | no | `github.ref_name` | Branch the pull request targets. |
| `labels` | no | `""` | Comma-separated labels to add. |
| `commit-user-name` | no | `github-actions[bot]` | Login of the account `github-token` belongs to (`<app-slug>[bot]` for a GitHub App). Only used to recognise pull requests opened or closed by this action when the token's own login cannot be determined (`GITHUB_TOKEN`, GitHub App tokens). The commit is always authored by the token's account. |
| `commit-user-id` | no | `""` | No longer used, since the commit is authored by the token's account. Kept so that existing workflows do not break. |

## Outputs

| Output | Description |
|---|---|
| `created` | `true` if this run created a pull request, otherwise `false`. |
| `pull-request-url` | URL of the created pull request (empty if none was created). |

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
        uses: OWNER/REPO/create-pull-request@v1
        with:
          github-token: ${{ secrets.GITHUB_TOKEN }}
          branch: chore/bump/2.0.0
          title: "chore: bump to 2.0.0"
          body: "Bumps the version to 2.0.0."
          labels: dependencies

      - name: Show result
        run: echo "created=${{ steps.pr.outputs.created }} url=${{ steps.pr.outputs.pull-request-url }}"
```

Replace `OWNER/REPO` with the repository that hosts this action and pin a tag or
commit SHA. A relative path such as `./create-pull-request` only works when the
workflow runs in the same repository as the action.

## Notes

- Pull requests created with the default `GITHUB_TOKEN` do not trigger other
  workflows (for example your CI checks). To have checks run on the pull
  request, pass a personal access token or a GitHub App token as `github-token`.
- If you use a GitHub App token, set `commit-user-name` to `<app-slug>[bot]`, so
  that the action recognises the pull requests it opened. The commit is
  attributed to the app and signed by GitHub automatically.
