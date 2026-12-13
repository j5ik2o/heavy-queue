#!/bin/bash
# Builds, lists or removes this tool's images, build cache and volumes on the remote
# hosts. Only things this tool made are touched: the image repository
# heavy-queue-remote-check, the buildx builder of the same name (its cache only),
# and the volumes labelled heavy-queue-remote-check.
# Usage: image.sh build|inventory|clean|cache-reset|purge [host...]   (default: hosts in the config)
#   build        build every image of image-ref.sh --all in the named builder and load it
#   inventory    list what this tool has on each host
#   clean        remove tags no image here has now, and the builder's cache unused for
#                HQRC_BUILD_CACHE_DAYS (7) days (keeps the volumes and the recent cache)
#   cache-reset  remove the volumes no container is using; the next run makes them anew
#   purge        clean, then remove the builder, every tag and the volumes
set -euo pipefail
here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
config_dir="${HQRC_CONFIG_DIR:-$HOME/.config/heavy-queue-remote-check}"
label=heavy-queue-remote-check
action=${1:?usage: image.sh build|inventory|clean|cache-reset|purge [host...]}; shift
images="$("$here/image-ref.sh" --all)"
default_rust="$(env -u HQRC_EXTRA_APT_PACKAGES -u HQRC_RUST_TARGETS "$here/image-ref.sh" rust)"
keep="$(echo "$images" | awk '{print $2}' | tr '\n' ' ')$default_rust "
days="${HQRC_BUILD_CACHE_DAYS:-7}"
[[ "$days" =~ ^[0-9]+$ ]] || { echo "HQRC_BUILD_CACHE_DAYS must be a number of days" >&2; exit 2; }
extra_apt="${HQRC_EXTRA_APT_PACKAGES:-}"
rust_targets="${HQRC_RUST_TARGETS:-}"
extra_apt_re='^[a-zA-Z0-9.+_:@ -]*$'
rust_targets_re='^[a-zA-Z0-9._ -]*$'
[[ "$extra_apt" =~ $extra_apt_re ]] || { echo "HQRC_EXTRA_APT_PACKAGES contains invalid characters" >&2; exit 2; }
[[ "$rust_targets" =~ $rust_targets_re ]] || { echo "HQRC_RUST_TARGETS contains invalid characters" >&2; exit 2; }
hosts=("$@")
if [ "${#hosts[@]}" -eq 0 ]; then
  while read -r h _; do hosts+=("$h"); done < <(grep -Ev '^[[:space:]]*(#|$)' "$config_dir/hosts")
fi
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=5)

for h in "${hosts[@]}"; do
  echo "== $h ($action)"
  case "$action" in
    build)
      while read -r name ref; do
        echo "-- $name $ref"
        build_args=""
        if [ "$name" = rust ]; then
          ctx=(-C "$here" Dockerfile inner.sh)
          [ -n "$extra_apt" ] && build_args="$build_args --build-arg EXTRA_APT_PACKAGES='$extra_apt'"
          [ -n "$rust_targets" ] && build_args="$build_args --build-arg RUST_TARGETS='$rust_targets'"
        else
          ctx=(-C "$here/images/$name" .)
        fi
        tar -cf - "${ctx[@]}" | ssh "${ssh_opts[@]}" "$h" "
          set -e; ctx=\$(mktemp -d); trap 'rm -rf \$ctx' EXIT; tar -C \$ctx -xf -
          docker buildx inspect $label >/dev/null 2>&1 || docker buildx create --name $label --driver docker-container \
            --driver-opt network=host --buildkitd-flags '--allow-insecure-entitlement network.host' >/dev/null
          docker buildx build --builder $label --allow network.host --network host --load \
            --label $label=1 $build_args -t $ref \$ctx
          docker image inspect $ref --format '{{.Id}} {{.Size}}'"
      done <<< "$images" ;;
    inventory)
      ssh -n "${ssh_opts[@]}" "$h" "
        docker images --filter reference='$label:*' --format 'image {{.Repository}}:{{.Tag}} {{.Size}}'
        docker volume ls --filter label=$label --format 'volume {{.Name}}'
        docker ps -a --filter label=$label --format 'container {{.Names}} {{.Status}}'
        docker buildx inspect $label >/dev/null 2>&1 && docker buildx du --builder $label 2>/dev/null | tail -1 | sed 's/^/builder cache /' || echo 'builder none'
        ls ~/.cache/heavy-queue-remote-check 2>/dev/null | sed 's/^/state /'" ;;
    cache-reset)
      ssh -n "${ssh_opts[@]}" "$h" "
        for v in \$(docker volume ls -q --filter label=$label); do
          docker volume rm \"\$v\" >/dev/null 2>&1 && echo \"removed \$v\" || echo \"kept \$v (in use)\"
        done" ;;
    clean|purge)
      ssh -n "${ssh_opts[@]}" "$h" "
        for ref in \$(docker images --filter reference='$label:*' --format '{{.Repository}}:{{.Tag}}'); do
          [ '$action' = clean ] && case ' $keep' in *\" \$ref \"*) true ;; *) false ;; esac && continue
          docker rmi \"\$ref\"
        done
        docker buildx inspect $label >/dev/null 2>&1 && docker buildx prune --builder $label -af --filter until=$((days * 24))h >/dev/null || true
        if [ '$action' = purge ]; then
          docker buildx inspect $label >/dev/null 2>&1 && docker buildx rm $label || true
          for v in \$(docker volume ls -q --filter label=$label); do
            docker volume rm \"\$v\"
          done
          rm -rf ~/.cache/heavy-queue-remote-check
        fi" ;;
    *) echo "unknown action $action" >&2; exit 2 ;;
  esac
done
