#!/usr/bin/env bash
set -euo pipefail

get_safe_workspace_name() {
    local folder_name="$1"
    local full_path="$2"

    local safe
    safe="$(printf '%s' "$folder_name" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9-]+/-/g; s/-{2,}/-/g; s/^-+//; s/-+$//')"

    if [[ -z "$safe" ]]; then
        safe="workspace"
    fi

    local lower_path hash
    lower_path="$(printf '%s' "$full_path" | tr '[:upper:]' '[:lower:]')"

    if command -v sha256sum >/dev/null 2>&1; then
        hash="$(printf '%s' "$lower_path" | sha256sum | awk '{print $1}')"
    elif command -v shasum >/dev/null 2>&1; then
        hash="$(printf '%s' "$lower_path" | shasum -a 256 | awk '{print $1}')"
    elif command -v openssl >/dev/null 2>&1; then
        hash="$(printf '%s' "$lower_path" | openssl dgst -sha256 | awk '{print $NF}')"
    else
        echo "Unable to compute SHA256 hash: install sha256sum, shasum, or openssl." >&2
        exit 1
    fi

    printf '%s-%s\n' "$safe" "${hash:0:6}"
}

get_workspace_mirror_path() {
    local absolute_path="$1"

    local drive=""
    local rest=""
    local normalized
    normalized="${absolute_path//\//\\}"

    # Keep multiple path forms for portability:
    # - WSL usually provides /mnt/<drive>/...
    # - Some bash environments on Windows can provide <drive>:\... or /<drive>/...
    # We always normalize to a WSL-style /mnt/<drive>/... container path.
    if [[ "$normalized" =~ ^([A-Za-z]):\\(.*)$ ]]; then
        drive="${BASH_REMATCH[1],,}"
        rest="${BASH_REMATCH[2]}"
    elif [[ "$absolute_path" =~ ^/mnt/([A-Za-z])/(.*)$ ]]; then
        drive="${BASH_REMATCH[1],,}"
        rest="${BASH_REMATCH[2]//\//\\}"
    elif [[ "$absolute_path" =~ ^/([A-Za-z])/(.*)$ ]]; then
        drive="${BASH_REMATCH[1],,}"
        rest="${BASH_REMATCH[2]//\//\\}"
    else
        echo "Path format is not supported for workspace mirroring: $absolute_path" >&2
        exit 1
    fi

    rest="${rest##\\}"
    rest="${rest%%\\}"

    if [[ -z "$rest" ]]; then
        printf '/mnt/%s\n' "$drive"
        return
    fi

    local -a out_segments=()
    local IFS='\\'
    read -r -a segments <<< "$rest"

    local segment safe_segment
    for segment in "${segments[@]}"; do
        [[ -z "$segment" ]] && continue

        # Preserve segment casing so paths like /mnt/d/Docker remain unchanged.
        safe_segment="$(printf '%s' "$segment" | sed -E 's/[^A-Za-z0-9._-]+/-/g; s/-{2,}/-/g; s/^-+//; s/-+$//')"
        if [[ -z "$safe_segment" ]]; then
            safe_segment="dir"
        fi

        out_segments+=("$safe_segment")
    done

    if [[ ${#out_segments[@]} -eq 0 ]]; then
        printf '/mnt/%s\n' "$drive"
    else
        printf '/mnt/%s/%s\n' "$drive" "$(IFS='/'; echo "${out_segments[*]}")"
    fi
}

if ! command -v docker >/dev/null 2>&1; then
    echo "Docker CLI was not found in PATH. Install Docker Desktop and ensure docker is available." >&2
    exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
compose_file="$script_dir/docker-compose.yml"
if [[ ! -f "$compose_file" ]]; then
    echo "Compose file not found: $compose_file" >&2
    exit 1
fi

current_path="$(pwd -P)"
leaf_name="$(basename "$current_path")"
workspace_name="$(get_safe_workspace_name "$leaf_name" "$current_path")"
workspace_mirror_path="$(get_workspace_mirror_path "$current_path")"

export WORKSPACE_HOST_PATH="$current_path"
export WORKSPACE_MIRROR_PATH="$workspace_mirror_path"
export COMPOSE_PROJECT_NAME="pi-$workspace_name"

echo "Starting pi-agent for workspace '$workspace_name'"
echo "Host path: $current_path"
echo "Container path: $workspace_mirror_path"

docker_args=(compose -f "$compose_file" run --rm pi-agent)
if [[ $# -gt 0 ]]; then
    docker_args+=("$@")
fi

set +e
docker "${docker_args[@]}"
exit_code=$?
set -e

if [[ $exit_code -ne 0 ]]; then
    exit "$exit_code"
fi
