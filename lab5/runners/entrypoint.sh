#!/bin/sh
set -eu

RUNNER_TOKEN=$(cat "${RUNNER_TOKEN_FILE}") 

sed "s|__RUNNER_TOKEN__|${RUNNER_TOKEN}|" "${CONFIG_TEMPLATE}" > /etc/gitlab-runner/config.toml

# k8s-only: wait kubeconfig from k3s, replace address
if [ -n "${K3S_KUBECONFIG:-}" ]; then
  until [ -s "${K3S_KUBECONFIG}" ]; do
    echo "waiting for k3s kubeconfig..."; sleep 2
  done
  sed 's|https://127.0.0.1:6443|https://k3s:6443|' "${K3S_KUBECONFIG}" > /etc/gitlab-runner/kubeconfig.yaml
  export KUBECONFIG=/etc/gitlab-runner/kubeconfig.yaml
fi

exec gitlab-runner run --working-directory=/home/gitlab-runner