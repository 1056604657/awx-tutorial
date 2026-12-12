#!/usr/bin/env bash
# Install the Kubernetes portion of this repository's AWX pilot.
set -euo pipefail
cd "$(dirname "$0")"
pg_name=awx-baidu-postgres
pg_file=awx/instance/postgres-secret.yaml
k=(kubectl -n awx)

echo "Kubernetes context: $(kubectl config current-context)"
kubectl apply --server-side -f awx/operator/operator-2.19.1.yaml
kubectl wait --for=condition=Established crd/awxs.awx.ansible.com --timeout=2m
"${k[@]}" rollout status deployment/awx-operator-controller-manager --timeout=5m

instance=$("${k[@]}" get awx awx --ignore-not-found -o name)
if [[ -n $instance ]]; then
  old_pg=$("${k[@]}" get awx awx -o jsonpath='{.spec.postgres_configuration_secret}')
  if [[ $old_pg != "$pg_name" ]]; then
    echo "现有 AWX 使用其他数据库配置。请先按迁移流程备份并验证恢复。" >&2
    exit 1
  fi
fi

validate_pg() {
  python3 -c '
import base64, json, sys
s = json.load(sys.stdin)
if s["kind"] != "Secret" or s["metadata"]["name"] != "awx-baidu-postgres" or s["metadata"].get("namespace") != "awx":
    sys.exit("数据库 Secret 的名称和命名空间应与样例一致")
data = s.get("data", {})
plain = s.get("stringData", {})
keys = ("host", "port", "database", "username", "password", "type")
values = {k: plain.get(k, base64.b64decode(data.get(k, "")).decode()) for k in keys}
invalid = [k for k, v in values.items() if not isinstance(v, str) or not v.strip() or "REPLACE_WITH" in v]
if invalid:
    sys.exit("数据库 Secret 字段缺失或仍为占位符: " + ", ".join(invalid))
if any(c in values["password"] for c in (chr(34), chr(39), chr(92), chr(10), chr(13))):
    sys.exit("数据库密码含当前 Operator 配置模板不支持的引号、反斜杠或换行符")
if values["type"] != "unmanaged":
    sys.exit("请按样例配置外部可写数据库连接")
if not values["port"].isdigit() or not 0 < int(values["port"]) < 65536:
    sys.exit("数据库端口无效")
'
}

existing=$("${k[@]}" get secret "$pg_name" --ignore-not-found -o name)
if [[ -n $existing ]]; then
  echo "使用集群中已有的 $existing。修改数据库连接请先按数据库变更流程更新该 Secret。"
else
  if [[ ! -e $pg_file && ${1:-} == --prompt ]]; then
    # Keep the password out of command arguments and the checkout.
    python3 -c '
import getpass, json, sys

def ask(label, default=""):
    print(label, file=sys.stderr, end="", flush=True)
    return input().strip() or default

data = {
    "type": "unmanaged",
    "host": ask("百度云 PostgreSQL 内网读写域名："),
    "port": ask("端口 [5432]：", "5432"),
    "database": ask("数据库名 [awx]：", "awx"),
    "username": ask("数据库用户 [awx]：", "awx"),
    "password": getpass.getpass("数据库密码："),
    "sslmode": "require",
    "target_session_attrs": "read-write",
}
if not all(data.values()) or not data["port"].isdigit() or not 0 < int(data["port"]) < 65536:
    sys.exit("请检查数据库参数")
if any(c in data["password"] for c in (chr(34), chr(39), chr(92))):
    sys.exit("请使用不含引号和反斜杠的数据库密码")
json.dump({"apiVersion": "v1", "kind": "Secret", "type": "Opaque",
           "metadata": {"name": "awx-baidu-postgres", "namespace": "awx"},
           "stringData": data}, sys.stdout)
' | "${k[@]}" create -f -
  else
    if [[ ! -f $pg_file ]] || grep -q REPLACE_WITH "$pg_file"; then
      echo "请复制 ${pg_file}.example 到 ${pg_file}，填入百度云数据库信息后重试。" >&2
      exit 1
    fi
    "${k[@]}" create --dry-run=client -f "$pg_file" -o json | validate_pg
    "${k[@]}" create -f "$pg_file"
  fi
fi

"${k[@]}" get secret "$pg_name" -o json | validate_pg
"${k[@]}" apply -f awx/instance/awx.yaml
for name in awx-web awx-task; do
  deadline=$((SECONDS + 600))
  while true; do
    found=$("${k[@]}" get deployment "$name" --ignore-not-found -o name)
    [[ -z $found ]] || break
    if (( SECONDS >= deadline )); then
      echo "等待 $name 超时。请检查 awx-manager 日志、数据库连接和命名空间事件。" >&2
      exit 1
    fi
    sleep 5
  done
  "${k[@]}" rollout status "deployment/$name" --timeout=10m
done
"${k[@]}" get service awx-service
echo 'Web 和 Task 已就绪。打开 UI：kubectl -n awx port-forward --address 127.0.0.1 svc/awx-service 8043:80'
