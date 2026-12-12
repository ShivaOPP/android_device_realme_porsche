# SPDX-License-Identifier: Apache-2.0

# From the root of a synced Lunaris 16.2 checkout:
#   source device/realme/porsche/vendorsetup.sh
#   lunaris_porsche_sync [--crdroid]
# GitHub access to the private Dolby repository and Git LFS are required.
lunaris_porsche_sync() (
    set -e -o pipefail

    local kernel_branch=lunaris-16
    case "${1-}" in
        '') ;;
        --crdroid) kernel_branch=lunaris-16-crdroid ;;
        *) printf 'Usage: lunaris_porsche_sync [--crdroid]\n' >&2; return 2 ;;
    esac
    if [[ $# -gt 1 || ! -f build/envsetup.sh || ! -d .repo ]]; then
        printf 'Run lunaris_porsche_sync from the root of a synced Lunaris checkout.\n' >&2
        return 2
    fi

    local root
    root=$(pwd -P)

    checkout_porsche_project() {
        local project_path="$1" url="$2" branch="$3"
        local checkout="$root/$project_path" revision
        if [[ ! -e "$checkout" && ! -L "$checkout" ]]; then
            git clone --no-tags --single-branch --branch "$branch" "$url" "$checkout" || return
        else
            if [[ "$(git -C "$checkout" rev-parse --show-toplevel 2>/dev/null)" != "$checkout" ||
                  -n "$(git -C "$checkout" status --porcelain)" ]]; then
                printf 'Expected a clean Git checkout at %s.\n' "$project_path" >&2
                return 1
            fi
            git -C "$checkout" fetch --no-tags "$url" "refs/heads/$branch" || return
            revision=$(git -C "$checkout" rev-parse FETCH_HEAD) || return
            if ! git -C "$checkout" merge --ff-only "$revision"; then
                printf 'The current history at %s diverges from %s.\n' "$project_path" "$branch" >&2
                return 1
            fi
        fi
        if [[ -n "$(git -C "$checkout" lfs ls-files --name-only)" ]]; then
            git -C "$checkout" lfs pull "$url" || return
            git -C "$checkout" lfs fsck --objects HEAD || return
        fi
    }

    command -v python3 >/dev/null || return
    git lfs version >/dev/null || return
    local first=device/realme/porsche
    checkout_porsche_project "$first" https://github.com/ShivaOPP/android_device_realme_porsche.git lunaris-16 || return

    local -a pending=("$first")
    local -A seen=(["$first"]=1)
    local index project_path dependencies path url branch
    for (( index=0; index < ${#pending[@]}; index++ )); do
        project_path=${pending[index]}
        [[ -f "$project_path/custom.dependencies" ]] || continue
        dependencies=$(python3 - "$project_path/custom.dependencies" <<'PY'
import json
import re
import sys
from pathlib import PurePosixPath

with open(sys.argv[1], encoding="utf-8") as source:
    for project in json.load(source):
        target = project["target_path"]
        path = PurePosixPath(target)
        name = project["repository"]
        branch = project["branch"]
        if (not re.fullmatch(r"(device|hardware|kernel|vendor)/[\w./-]+", target)
                or ".." in path.parts or "." in path.parts
                or not re.fullmatch(r"[\w.-]+/[\w.-]+", name)
                or not re.fullmatch(r"[\w./-]+", branch)):
            raise ValueError(f"Invalid dependency entry in {sys.argv[1]}")
        host = {"github": "github.com", "gitlab": "gitlab.com"}[project.get("remote", "github")]
        print(f"{target}\thttps://{host}/{name}.git\t{branch}")
PY
        ) || return
        [[ -n "$dependencies" ]] || continue
        while IFS=$'\t' read -r path url branch; do
            [[ -z "${seen[$path]+x}" ]] || continue
            if [[ "$path" == kernel/oneplus/sm8350 ]]; then
                branch=$kernel_branch
            fi
            checkout_porsche_project "$path" "$url" "$branch" || return
            seen["$path"]=1
            pending+=("$path")
        done <<< "$dependencies"
    done

    cherry_pick_repo_patches() {
        local repo_path="$1" url="$2" branch="$3"
        shift 3
        local checkout="$root/$repo_path"
        if [[ "$(git -C "$checkout" rev-parse --show-toplevel 2>/dev/null)" != "$checkout" ||
              -n "$(git -C "$checkout" status --porcelain)" ]]; then
            printf 'Expected a clean Git checkout at %s.\n' "$repo_path" >&2
            return 1
        fi
        git -C "$checkout" fetch --no-tags "$url" "refs/heads/$branch" || return
        local patch
        for patch in "$@"; do
            if git -C "$checkout" merge-base --is-ancestor "$patch" HEAD ||
               git -C "$checkout" diff "$patch^" "$patch" | git -C "$checkout" apply --reverse --check 2>/dev/null; then
                printf 'The Porsche patch %s for %s is already applied.\n' "$patch" "$repo_path"
            else
                git -C "$checkout" merge-base --is-ancestor "$patch" FETCH_HEAD || return
                if ! git -C "$checkout" cherry-pick -x "$patch"; then
                    git -C "$checkout" cherry-pick --abort
                    return 1
                fi
            fi
        done
    }

    cherry_pick_repo_patches \
        frameworks/base \
        https://github.com/ShivaOPP/frameworks_base.git \
        lunaris-16 \
        656f2093e3ed6dfb5461e7713350514d59e66d5b \
        42ab9282852750e3fc8ed09384e8ae9f6af732fb || return

    cherry_pick_repo_patches \
        hardware/qcom-caf/sm8350/display \
        https://github.com/ShivaOPP/android_hardware_qcom_display.git \
        lineage-23.2-caf-sm8350 \
        402e8d67143ba94aaab85f2cd13fdc7660ef4666 || return

    cherry_pick_repo_patches \
        packages/apps/Matlog \
        https://github.com/ShivaOPP/packages_apps_Matlog.git \
        16.2 \
        5056e43e286e653006b6775e0afc8a9a0ea70349 || return

    checkout_porsche_project packages/apps/GameBar https://github.com/kenway214/packages_apps_GameBar.git lineage-23.2 || return
)
