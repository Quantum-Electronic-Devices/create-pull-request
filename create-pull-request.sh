#!/usr/bin/env bash
# Commits the changes in the working tree to one fixed branch and keeps one pull request for it up to date.
# Run by action.yml; every input arrives as an environment variable (see the step's `env`).
set -euo pipefail

: "${GH_TOKEN:?}" "${GH_REPO:?}" "${SERVER_URL:?}" "${BRANCH:?}" "${BASE_BRANCH:?}" "${TITLE:?}"
: "${FILES=}" "${BODY=}" "${COMMIT_MESSAGE=}" "${LABELS=}" "${COMMIT_USER_NAME:?}" "${COMMIT_USER_ID:?}"
: "${GITHUB_OUTPUT:?}"
GITHUB_STEP_SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
commit_message="${COMMIT_MESSAGE:-${TITLE}}"

result=""
pr_url=""
finish() {
  local rc=$?
  trap - EXIT
  {
    echo "result=${result}"
    if [[ "${result}" == "created" ]]; then echo "created=true"; else echo "created=false"; fi
    echo "pull-request-url=${pr_url}"
  } >> "${GITHUB_OUTPUT}"
  exit "${rc}"
}
trap finish EXIT

if [[ ! "${BRANCH}" =~ ^[A-Za-z0-9][A-Za-z0-9._/+-]*$ ]] || ! git check-ref-format "refs/heads/${BRANCH}"; then
  echo "::error::'branch' is not a valid branch name"
  exit 1
fi
if [[ "${BRANCH}" == "${BASE_BRANCH}" ]]; then
  echo "::error::'branch' must not be the base branch, because it is overwritten"
  exit 1
fi
if [[ ! "${COMMIT_USER_NAME}" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\[bot\])?$ ]]; then
  echo "::error::'commit-user-name' is not a valid GitHub login"
  exit 1
fi
if [[ ! "${COMMIT_USER_ID}" =~ ^[0-9]+$ ]]; then
  echo "::error::'commit-user-id' must be a number"
  exit 1
fi
author_email="${COMMIT_USER_ID}+${COMMIT_USER_NAME}@users.noreply.github.com"

files=()
while IFS= read -r file; do
  file="${file#"${file%%[![:space:]]*}"}"
  file="${file%"${file##*[![:space:]]}"}"
  [[ -n "${file}" ]] && files+=("${file}")
done <<< "${FILES}"

# The checkout does not persist credentials, so git gets the token from a credential helper that reads it from the
# environment. The token never appears in a command line, a URL or the log.
export GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0="credential.${SERVER_URL}.helper"
export GIT_CONFIG_VALUE_0=""
export GIT_CONFIG_KEY_1="credential.${SERVER_URL}.helper"
# shellcheck disable=SC2016 # expanded by the helper when git calls it, not here
export GIT_CONFIG_VALUE_1='!f() { echo username=x-access-token; echo "password=${GH_TOKEN}"; }; f'

# The account the pull requests belong to: the owner of the token if it can be determined (personal access tokens),
# otherwise the commit user (GITHUB_TOKEN, GitHub App tokens).
# GitHub App installation tokens get 403 from /user. On an HTTP error gh prints the error body to stdout, so its
# output is used only if the call succeeded.
if ! me="$(gh api user --jq '.login' 2>/dev/null)" || [[ -z "${me}" ]]; then
  me="${COMMIT_USER_NAME}"
fi

# Pull requests from the branch, newest first. Assigned separately so that an API failure stops the run.
pulls="$(gh api -X GET "repos/${GH_REPO}/pulls" \
           -f state=all -f sort=created -f direction=desc -f per_page=100 -f head="${GH_REPO%%/*}:${BRANCH}" \
           --jq '.[] | [.number, .state, (if .merged_at then "merged" else "unmerged" end), .user.login, .html_url] | @tsv')"
open_number="" open_url="" open_author=""
last_closed_number="" last_closed_author=""
while IFS=$'\t' read -r number state merged author url; do
  [[ -n "${number}" ]] || continue
  if [[ "${state}" == "open" ]]; then
    [[ -n "${open_number}" ]] || { open_number="${number}"; open_url="${url}"; open_author="${author}"; }
  elif [[ "${merged}" == "unmerged" && -z "${last_closed_number}" ]]; then
    last_closed_number="${number}"
    last_closed_author="${author}"
  fi
done <<< "${pulls}"

if [[ -n "${open_number}" && "${open_author,,}" != "${me,,}" ]]; then
  echo "::error::Pull request #${open_number} from ${BRANCH} was opened by ${open_author}, not by ${me}; not touching it"
  exit 1
fi

# The tip of the branch as it is now. ls-remote also fails loudly on an authentication problem.
old_sha="$(git ls-remote --heads origin "refs/heads/${BRANCH}" | cut -f1)"

# Only the given files, or else every modification of a file that is already tracked (no untracked file slips in).
if [[ ${#files[@]} -gt 0 ]]; then
  git add -- "${files[@]}"
else
  git add --update -- .
fi
# Ends the run when the base branch already has the result.
nothing_to_change() {
  echo "Nothing to change on ${BASE_BRANCH}." >> "${GITHUB_STEP_SUMMARY}"
  if [[ -n "${open_number}" ]]; then
    # E.g. the same change was merged another way: the open pull request is obsolete.
    gh pr close "${open_number}" --delete-branch --comment "Closing: \`${BASE_BRANCH}\` already has these changes."
    pr_url="${open_url}"
    result="closed"
    echo "Closed ${open_url}, ${BASE_BRANCH} already has these changes"
  else
    result="up-to-date"
    echo "Nothing to change on ${BASE_BRANCH}"
  fi
  exit 0
}
if git diff --cached --quiet; then
  nothing_to_change
fi

mapfile -t staged < <(git diff --cached --name-only)

# The changed lines of each file, for the log, the step summary and the pull request.
summary=""
for file in "${staged[@]}"; do
  changes="$(git diff --cached --unified=0 -- "${file}" | grep -E '^[+-][^+-]' | sed -E 's/[[:space:]]*\\$//' || true)"
  [[ -n "${changes}" ]] || changes="(no changed lines to show)"
  # shellcheck disable=SC2016 # literal backticks of Markdown code
  summary+="$(printf '### `%s`\n\n```diff\n%s\n```' "${file}" "${changes}")"$'\n\n'
  printf '%s\n%s\n' "${file}" "${changes}"
done
summary="${summary%$'\n'}"
echo "${summary}" >> "${GITHUB_STEP_SUMMARY}"

# Content of the given paths in a commit, as blob ids ("missing" for a path the commit does not have).
blobs_of() {
  local commit="$1" path
  shift
  for path in "$@"; do git rev-parse --verify --quiet "${commit}:${path}" || echo missing; done
}
# Content of the given paths in the index (the new result).
staged_blobs_of() {
  local path
  for path in "$@"; do git rev-parse --verify --quiet ":${path}" || echo missing; done
}
# The paths a single-parent commit changes, sorted.
changed_by() {
  git diff --name-only "$1~1" "$1" | sort
}

if [[ -n "${open_number}" ]]; then
  # The branch is overwritten, so make sure nobody else committed to it. Merge commits ("Update branch") are fine.
  # Assigned separately so that an API failure stops the run.
  commits="$(gh api "repos/${GH_REPO}/pulls/${open_number}/commits" --paginate \
               --jq '.[] | [.sha, (.parents | length), .commit.author.email] | @tsv')"
  bot_commit=""
  while IFS=$'\t' read -r sha parents email; do
    [[ -n "${sha}" && "${parents}" == "1" ]] || continue
    if [[ "${email}" != "${author_email}" ]]; then
      echo "::error::${BRANCH} has commits by somebody else; not overwriting them. Merge or close ${open_url}."
      exit 1
    fi
    bot_commit="${sha}"
  done <<< "${commits}"
  # Nothing to push if the last commit of this action has the same result, built on the same version of the files.
  if [[ -n "${bot_commit}" ]]; then
    git fetch --quiet --no-tags --depth=2 origin "${bot_commit}"
    mapfile -t paths < <({ printf '%s\n' "${staged[@]}"; changed_by "${bot_commit}"; } | sort -u)
    if [[ "$(blobs_of "${bot_commit}" "${paths[@]}")" == "$(staged_blobs_of "${paths[@]}")" \
          && "$(blobs_of "${bot_commit}~1" "${paths[@]}")" == "$(blobs_of HEAD "${paths[@]}")" ]]; then
      pr_url="${open_url}"
      result="unchanged"
      echo "${open_url} already has this result, nothing to do"
      exit 0
    fi
  fi
elif [[ -n "${last_closed_number}" && "${last_closed_author,,}" == "${me,,}" ]]; then
  # Somebody else closed the last pull request without merging it: do not offer the same result again.
  closed_by="$(gh api "repos/${GH_REPO}/issues/${last_closed_number}" --jq '.closed_by.login // ""')"
  if [[ "${closed_by,,}" != "${me,,}" ]]; then
    git fetch --quiet --no-tags --depth=2 origin "refs/pull/${last_closed_number}/head"
    if [[ "$(changed_by FETCH_HEAD)" == "$(printf '%s\n' "${staged[@]}" | sort)" \
          && "$(blobs_of FETCH_HEAD "${staged[@]}")" == "$(staged_blobs_of "${staged[@]}")" ]]; then
      result="declined"
      echo "This result was declined in pull request #${last_closed_number}, nothing to do"
      exit 0
    fi
  fi
fi

# The base branch may have moved on since the checkout, e.g. the previous pull request of this action was merged while
# this run was working. If its newest commit already has the result, a pull request would change nothing.
git fetch --quiet --no-tags --depth=1 origin "refs/heads/${BASE_BRANCH}"
if [[ "$(blobs_of FETCH_HEAD "${staged[@]}")" == "$(staged_blobs_of "${staged[@]}")" ]]; then
  nothing_to_change
fi

git checkout --quiet -B "${BRANCH}"
git -c user.name="${COMMIT_USER_NAME}" -c user.email="${author_email}" commit --quiet -m "${commit_message}"
# --force-with-lease: only overwrite the exact commit seen above (or, if there was none, only create the branch), so a
# push from somebody else in the meantime is never clobbered.
git push --quiet --force-with-lease="refs/heads/${BRANCH}:${old_sha}" origin "HEAD:refs/heads/${BRANCH}"

if [[ -n "${BODY}" ]]; then
  body="$(printf '%s\n\n## Changes\n\n%s\n' "${BODY%$'\n'}" "${summary}")"
else
  body="$(printf '## Changes\n\n%s\n' "${summary}")"
fi
if [[ -n "${open_number}" ]]; then
  gh pr edit "${open_number}" --title "${TITLE}" --body "${body}" >/dev/null
  pr_url="${open_url}"
  result="updated"
  echo "Updated ${open_url}"
  exit 0
fi

pr_url="$(gh pr create --head "${BRANCH}" --base "${BASE_BRANCH}" --title "${TITLE}" --body "${body}")"
result="created"
echo "Created ${pr_url}"

# A missing label must not undo a created pull request.
IFS=',' read -r -a label_list <<< "${LABELS}"
for label in "${label_list[@]}"; do
  label="${label#"${label%%[![:space:]]*}"}"
  label="${label%"${label##*[![:space:]]}"}"
  [[ -n "${label}" ]] || continue
  gh pr edit "${pr_url}" --add-label "${label}" >/dev/null || echo "::warning::Could not add the '${label}' label"
done
