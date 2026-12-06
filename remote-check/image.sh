#!/bin/bash
# Builds, lists or removes this tool's image, build cache and volumes on the Spark
# hosts. Only things this tool made are touched: the image repository
# heavy-queue-remote-check, the buildx builder of the same name (its cache only),
# and the volumes labelled heavy-queue-remote-check.
# Usage: image.sh build|inventory|clean|purge [host...]   (default: hosts in the config)
#   build      build the image for IMAGE_TAG in the named builder and load it
#   inventory  list what this tool has on each host
#   clean      remove old image tags and the named builder's cache (keeps the volume)
#   purge      clean, then remove the builder, every tag and the volumes
set -euo pipefail
here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
config_dir="${HQRC_CONFIG_DIR:-$HOME/.config/heavy-queue-remote-check}"
label=heavy-queue-remote-check
tag="$(cat "$here/IMAGE_TAG")"
action=${1:?usage: image.sh build|inventory|clean|purge [host...]}; shift
hosts=("$@")
if [ "${#hosts[@]}" -eq 0 ]; then
  while read -r h _; do hosts+=("$h"); done < <(grep -Ev '^[[:space:]]*(#|$)' "$config_dir/hosts")
fi
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=5)

for h in "${hosts[@]}"; do
  echo "== $h ($action)"
  case "$action" in
    build)
      tar -C "$here" -cf - Dockerfile inner.sh | ssh "${ssh_opts[@]}" "$h" "
        set -e; ctx=\$(mktemp -d); trap 'rm -rf \$ctx' EXIT; tar -C \$ctx -xf -
        docker buildx inspect $label >/dev/null 2>&1 || docker buildx create --name $label --driver docker-container \
          --driver-opt network=host --buildkitd-flags '--allow-insecure-entitlement network.host' >/dev/null
        docker buildx build --builder $label --allow network.host --network host --load \
          --label $label=1 -t $label:$tag \$ctx
        docker image inspect $label:$tag --format '{{.Id}} {{.Size}}'" ;;
    inventory)
      ssh -n "${ssh_opts[@]}" "$h" "
        docker images --filter reference='$label:*' --format 'image {{.Repository}}:{{.Tag}} {{.Size}}'
        docker volume ls --filter label=$label --format 'volume {{.Name}}'
        docker ps -a --filter label=$label --format 'container {{.Names}} {{.Status}}'
        docker buildx inspect $label >/dev/null 2>&1 && docker buildx du --builder $label 2>/dev/null | tail -1 | sed 's/^/builder cache /' || echo 'builder none'
        ls ~/.cache/heavy-queue-remote-check 2>/dev/null | sed 's/^/state /'" ;;
    clean|purge)
      ssh -n "${ssh_opts[@]}" "$h" "
        for ref in \$(docker images --filter reference='$label:*' --format '{{.Repository}}:{{.Tag}}'); do
          [ '$action' = clean ] && [ \"\$ref\" = '$label:$tag' ] && continue
          docker rmi \"\$ref\"
        done
        docker buildx inspect $label >/dev/null 2>&1 && docker buildx prune --builder $label -af >/dev/null || true
        if [ '$action' = purge ]; then
          docker buildx inspect $label >/dev/null 2>&1 && docker buildx rm $label || true
          docker volume ls -q --filter label=$label | xargs -r docker volume rm
          rm -rf ~/.cache/heavy-queue-remote-check
        fi" ;;
    *) echo "unknown action $action" >&2; exit 2 ;;
  esac
done
