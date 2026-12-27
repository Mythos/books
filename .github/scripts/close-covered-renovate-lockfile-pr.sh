#!/usr/bin/env bash
set -euo pipefail

repo_api="repos/$GITHUB_REPOSITORY"
bot_branch=renovate/lock-file-maintenance
bot_ref="refs/heads/$bot_branch"
base_ref="refs/heads/$DEFAULT_BRANCH"

open_pulls() {
    gh api --method GET --paginate "$repo_api/pulls" \
        -f state=open -f head="$GITHUB_REPOSITORY_OWNER:$bot_branch" | jq -cs 'add'
}

refresh_refs() {
    local refs
    refs=$(git ls-remote --refs origin "$base_ref" "$bot_ref") || return
    live_base=$(awk -v ref="$base_ref" '$2 == ref { print $1 }' <<< "$refs")
    live_head=$(awk -v ref="$bot_ref" '$2 == ref { print $1 }' <<< "$refs")
}

matches_pull() {
    jq -e --arg repository "$GITHUB_REPOSITORY" --arg branch "$bot_branch" \
        --arg base "$DEFAULT_BRANCH" --arg head "$head_sha" '
        .user.login == "renovate[bot]" and
        .head.repo.full_name == $repository and .base.repo.full_name == $repository and
        .head.ref == $branch and .base.ref == $base and .head.sha == $head
    ' <<< "$1" >/dev/null
}

reopen_pull() {
    gh api --method PATCH "$pull_api" -f state=open --jq '.state' | grep -qx open
}

reopen_if_needed() {
    local pulls
    pulls=$(open_pulls) || return
    if [[ $(jq 'length' <<< "$pulls") == 0 && -n "$live_head" ]]; then
        reopen_pull
        echo "Reopened #$number because the repository refs changed."
    fi
}

pulls=$(open_pulls)
if [[ $(jq 'length' <<< "$pulls") != 1 ]]; then
    echo 'No unique open Renovate lockfile PR.'
    exit 0
fi

pull=$(jq -c '.[0]' <<< "$pulls")
number=$(jq -er '.number' <<< "$pull")
head_sha=$(jq -er '.head.sha' <<< "$pull")
pull_api="$repo_api/pulls/$number"
refresh_refs
base_sha=$live_base

if ! matches_pull "$pull" || [[ "$live_head" != "$head_sha" ]]; then
    echo "Leaving #$number open because the PR snapshot does not match the remote refs."
    exit 0
fi

sha_pattern='^[0-9a-f]{40}$'
[[ "$base_sha" =~ $sha_pattern && "$head_sha" =~ $sha_pattern ]]
merge_base=$(gh api "$repo_api/compare/$base_sha...$head_sha" --jq '.merge_base_commit.sha')
[[ "$merge_base" =~ $sha_pattern ]]
git fetch --no-tags --no-write-fetch-head --depth=1 origin "$base_sha" "$head_sha" "$merge_base"

changed_files=$(git diff --name-only --no-renames "$merge_base" "$head_sha" --)
while IFS= read -r file; do
    case "$file" in
        '') continue ;;
        composer.lock|pnpm-lock.yaml) ;;
        *)
            echo "Leaving #$number open because its diff includes files besides the lockfiles."
            exit 0
            ;;
    esac

    # A custom merge driver could silently discard a real lockfile change.
    merge_attribute=$(git check-attr "--source=$base_sha" merge -- "$file")
    case "$merge_attribute" in
        "$file: merge: unspecified"|"$file: merge: set") ;;
        *)
            echo "Leaving #$number open because a lockfile has a custom merge attribute."
            exit 0
            ;;
    esac
done <<< "$changed_files"

base_tree=$(git rev-parse --verify "$base_sha^{tree}")
if merged_tree=$(git -c merge.default= -c merge.renormalize=false merge-tree \
    --write-tree --no-messages "--merge-base=$merge_base" "$base_sha" "$head_sha"); then
    if [[ "$merged_tree" != "$base_tree" ]]; then
        echo "Leaving #$number open because it still changes the default branch."
        exit 0
    fi
else
    merge_status=$?
    if [[ "$merge_status" == 1 ]]; then
        echo "Leaving #$number open because its changes conflict with the default branch."
        exit 0
    fi
    exit "$merge_status"
fi

# Confirm the snapshot directly before closing. GitHub's close API has no SHA precondition.
pull=$(gh api "$pull_api")
refresh_refs
if ! matches_pull "$pull" || [[ $(jq -r '.state' <<< "$pull") != open ||
    "$live_base" != "$base_sha" || "$live_head" != "$head_sha" ]]; then
    echo "Skipping closure of #$number because the PR or its refs changed."
    exit 0
fi

closed=$(gh api --method PATCH "$pull_api" -f state=closed)
if [[ $(jq -r '.state' <<< "$closed") != closed ]]; then
    echo "Skipping branch cleanup because GitHub did not confirm closure of #$number." >&2
    exit 1
fi
if ! pull=$(gh api "$pull_api") || ! refresh_refs; then
    echo "Could not verify the state after closing #$number. Attempting to reopen it." >&2
    if ! reopen_pull; then
        echo "Could not confirm that #$number was reopened." >&2
    fi
    exit 1
fi
if [[ $(jq -r '.state' <<< "$pull") != closed ]]; then
    echo "Keeping the branch because #$number is open again."
    exit 0
fi
if ! matches_pull "$closed" || ! matches_pull "$pull" ||
    [[ "$live_base" != "$base_sha" || "$live_head" != "$head_sha" ]]; then
    reopen_if_needed
    exit 0
fi

push_url=$(git remote get-url --push --all origin)
repository_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY"
if [[ "$push_url" != "$repository_url" && "$push_url" != "$repository_url.git" ]]; then
    echo "Closed #$number but the configured push remote is not the expected repository." >&2
    exit 1
fi

if [[ $(open_pulls | jq 'length') != 0 ]]; then
    echo "Closed #$number but kept the branch because it is used by an open PR."
    exit 0
fi

refresh_refs
if [[ "$live_base" != "$base_sha" || "$live_head" != "$head_sha" ]]; then
    reopen_if_needed
    exit 0
fi

if git push --no-follow-tags "--force-with-lease=$bot_ref:$head_sha" origin ":$bot_ref"; then
    echo "Closed #$number and removed its covered Renovate branch."
    exit 0
fi

refresh_refs
if [[ -z "$live_head" ]]; then
    echo "Closed #$number and found its branch already removed."
elif [[ "$live_head" != "$head_sha" || "$live_base" != "$base_sha" ]]; then
    reopen_if_needed
else
    echo "Closed #$number but could not remove its branch." >&2
    exit 1
fi
