#!/usr/bin/env bash
set -euo pipefail

# Run from Git Bash on Windows. An optional argument overrides the SSH address.
bela_address=${1:-root@192.168.6.2}
repo_root=$(git -C "$(dirname -- "$0")" rev-parse --show-toplevel)
cd -- "$repo_root"

upload_list=$(mktemp)
trap 'rm -f -- "$upload_list"' EXIT

# Compare the working-tree files to Bela before touching their timestamps.
compare_files='
    set -e
    cd /root/Bela
    while IFS= read -r -d "" entry; do
        if [[ "$entry" == " "* ]]; then
            path=${entry:1}
        else
            # sha256sum prints the 64-character hash, a space, and a mode marker.
            path=${entry:66}
            if [[ -f "$path" && ! -L "$path" ]]; then
                actual=$(sha256sum --binary < "$path")
                if [[ "${actual:0:64}" == "${entry:0:64}" ]]; then continue; fi
            fi
        fi
        printf "%s\0" "$path"
    done
'

# Include files that were committed or reverted after a previous deployment.
{
    git ls-files --cached --others --exclude-standard --deduplicate -z -- projects/wi_pepper/
    git diff --name-only --diff-filter=ACMRT -z -- . ':(exclude)projects/wi_pepper/'
} |
    {
        regular_files=()
        while IFS= read -r -d '' path; do
            if [[ -L "$path" ]]; then
                # A leading space marks a link to transfer as a link.
                printf ' %s\0' "$path"
            elif [[ -f "$path" ]]; then
                regular_files+=("$path")
            fi
        done
        if (( ${#regular_files[@]} )); then
            sha256sum --binary --zero -- "${regular_files[@]}"
        fi
    } |
    ssh -T -- "$bela_address" "bash -c '$compare_files'" > "$upload_list"

if [[ -s "$upload_list" ]]; then
    # A Bela without a real-time clock can boot with timestamps older than its build.
    timestamp=$(date +%s)
    tar --create --verbose --file=- --no-recursion --null --files-from="$upload_list" |
        ssh -T -- "$bela_address" \
            "set -e
            board_time=\$(date +%s)
            if [ \"\$board_time\" -lt '$((timestamp - 5))' ]; then
                date -s '@$timestamp' >/dev/null
            fi
            tar -xmf - --no-same-owner -C /root/Bela"
else
    printf 'No changed files to upload.\n'
fi

# Let Make reuse the existing objects and retry any unfinished build.
ssh -t -- "$bela_address" 'make --no-print-directory -C /root/Bela PROJECT=wi_pepper run'
