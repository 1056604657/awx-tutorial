# 从零安装 AWX 并运行第一台机器

按顺序操作。下文以 GitLab 私有项目 awx-gitlab、AWX 命名空间 awx、项目 demo、STG 私网 Linux 为例。命令注明执行位置。首轮用 ClusterIP 加本机端口转发，无需域名。Operator 固定为 2.19.1，AWX、数据库和默认执行环境沿用该版本的配套值。首次上线前在本集群验证所用版本及镜像策略。

## 1 · 先收集这些值

| 谁提供 | 准备项 | 怎么验 |
|---|---|---|
| K8s 管理员 | 测试集群 context、能创建 CRD/RBAC/命名空间的账号、kubectl（带 kustomize）及 git | 在管理机运行下面的命令，确认当前 context 和节点 |
| 存储管理员 | 可动态分配的默认 StorageClass，支持 RWO，至少可分配 8Gi 给 PostgreSQL | 查看默认类和配额。若无默认类，在 awx.yaml 的 spec 下填 postgres_storage_class: 实际类名 |
| 平台管理员 | 节点有调度 AWX web、task、PostgreSQL、Operator 的 CPU/内存；能拉取清单引用的镜像 | PoC 可先预算约 4 vCPU、8 GiB 可用内存，再按调度事件和实际负载调整。内网集群提前准备镜像代理或镜像副本 |
| GitLab 管理员 | 一个私有空项目、HTTPS clone 地址、仅 read_repository 的 Deploy Token | 从 AWX 项目同步所在网络可解析并访问 GitLab HTTPS；自签 CA 需同时建立信任 |
| 主机负责人 | 一台 STG 私网 IP、SSH 端口、可登录的普通用户、Python 3、服务器 SSH 公钥 | 确认实际执行实例组/Pod 出口到目标端口有路由、安全组放行、返回路由，主机 sshd 正常。第二台稍后加入 |

在装有 kubectl 的管理机执行：

```sh
kubectl config current-context
kubectl get nodes
kubectl get storageclass
kubectl auth can-i create customresourcedefinitions.apiextensions.k8s.io
kubectl auth can-i create clusterroles.rbac.authorization.k8s.io
```

请管理员核对已有 AWX Operator 和 CRD 的版本及管理范围；同集群已有控制器时复用或与平台团队协调版本。管理机要能从 GitHub 拉取本仓库指定的上游 Kustomize 资源。隔离网可在联网管理机渲染清单，审阅后传到集群管理机 apply。

## 2 · 在 GitLab 建项目

GitLab → New project → Create blank project → 命名 awx-gitlab → Private，空项目不要初始化 README。下载并解压本仓库。以下在解压出的 awx-gitlab 目录执行，把 URL 换成你们的 clone 地址。推送使用个人 GitLab 写权限。

```sh
git init -b main
git add .
git commit -m "Add AWX pilot inventories and playbooks"
git remote add origin https://gitlab.example.com/ops/awx-gitlab.git
git push -u origin main
```

在项目 Settings → Repository → Deploy tokens 创建只读 token，安全保存生成的用户名和值，后面填进 AWX。保护 main，后续通过分支与合并请求（MR）修改。如暂时没有 Runner，CI 任务会 pending，可按团队手册在本地跑同一套校验。

## 3 · 安装控制器，再创建 AWX

管理机在仓库根目录执行：

```sh
kubectl kustomize deploy/awx/operator > /tmp/awx-operator-install.yaml
kubectl apply -f /tmp/awx-operator-install.yaml
kubectl wait --for=condition=Established crd/awxs.awx.ansible.com --timeout=2m
kubectl -n awx rollout status deployment/awx-operator-controller-manager --timeout=5m
kubectl apply -f deploy/awx/instance/awx.yaml
kubectl -n awx get awx,pod,pvc,svc
kubectl -n awx get pods -w
```

控制器清单含 awx 命名空间。第一次下载镜像及初始化数据库可能花数分钟，Ctrl-C 只结束观察。等 PostgreSQL PVC 为 Bound、数据库和 awx-web、awx-task Pod 均 Ready，迁移 Job 若存在应 Completed，然后执行：

```sh
kubectl -n awx rollout status deployment/awx-web --timeout=10m
kubectl -n awx rollout status deployment/awx-task --timeout=10m
kubectl -n awx get svc awx-service
kubectl -n awx get secret awx-admin-password -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n awx port-forward --address 127.0.0.1 svc/awx-service 8043:80
```

在**运行 port-forward 的电脑**打开 http://127.0.0.1:8043，以 admin 和上一步显示的密码登录，妥善保管密码。如果命令跑在远端管理机，从电脑另开 SSH 隧道 `ssh -L 8043:127.0.0.1:8043 运维用户@管理机`。多人试用时，各自用获准的端口转发，或让平台管理员配置内网 HTTPS Ingress 与证书，再分发正式地址。不要给同事共用管理员密码。

若卡住，先定位层次：

```sh
kubectl -n awx get events --sort-by=.lastTimestamp
kubectl -n awx get pods,pvc
kubectl -n awx describe awx awx
kubectl -n awx logs deployment/awx-operator-controller-manager -c awx-manager --tail=150
```

PVC Pending 查看 `kubectl -n awx describe pvc <名称>` 的 provisioner/配额事件；Pod Pending 检查资源、污点和 PVC；ImagePullBackOff 查看失败的**具体镜像**、仓库可达性和 pull secret；UI 可用但作业一直 Pending 时检查 task Pod、实例组容量和 EE 拉取。保留数据库 PVC 和 Operator 生成的 Secret。

## 4 · 把第一台机器的两个方向的信任配好

**AWX 如何证明自己**。在受控管理机用专用密钥对。以下是 OpenSSH 示例，生成时设置口令。将私钥存入团队密码库，稍后粘贴到 AWX。把公钥交给目标机管理员。

```sh
ssh-keygen -t ed25519 -f ~/.ssh/awx_demo_stg -C awx-demo-stg
cat ~/.ssh/awx_demo_stg.pub
```

目标机由管理员创建普通用户（示例 awxops），确认 home、登录 shell 和 sshd 公钥登录可用。以 **awxops 用户** 执行下列命令，把示例整行换成刚生成的真实公钥，保留原有授权。PoC 两个作业均无需 sudo。

```sh
install -d -m 700 ~/.ssh
printf '%s\n' 'ssh-ed25519 AAAA替换为实际公钥 awx-demo-stg' >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
command -v python3
```

**AWX 如何认出目标机**。让管理员通过云控制台等可信通道在目标机读取 sshd 的公钥及其指纹：

```sh
cat /etc/ssh/ssh_host_ed25519_key.pub
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

在 Git 分支中编辑 ssh/known_hosts，加入一行：`bce-demo-stg-01 ssh-ed25519 实际服务器公钥的Base64部分`。这里放的是服务器的 host key，前缀是 Inventory 主机别名。别名和 HostKeyAlias 必须完全一致；非 22 端口也沿用这个显式别名。同账号里名称也要唯一。机器重装后重新核实指纹，经 MR 替换该行。

编辑 inventory/baidu/demo/stg/manual.yml，把文档示例地址 192.0.2.11 改成真实私网 IP，填对端口，保留 pilot 组。提交并合入 main。此时登记信息包含 IP、端口及服务器公钥，登录私钥只保存在受控位置。

## 5 · 在 AWX UI 按这个顺序建对象

左侧菜单名称可能随语言变化。以下对象全部放在同一个 Organization（PoC 可用 Default）。

1. **Resources → Credentials → Add**。创建 gitlab-ops-read，类型 Source Control，Username 填 Deploy Token 用户名，Password 填 token 值。再建 ssh-demo-stg，类型 Machine，Username 填 awxops，SSH Private Key 粘贴管理机 ~/.ssh/awx_demo_stg 的完整私钥（含首尾行），Private Key Passphrase 填口令。权限提升留空。
2. **Projects → Add**。名称 ops-ansible，Source Control Type 选 Git，URL 填私有项目 HTTPS clone 地址，Branch 填 main，Credential 选 gitlab-ops-read。保存后点 Sync，进入同步任务看状态 Successful 和 commit。若为内部 CA，由管理员按 Operator 的 bundle_cacert_secret 配置 GitLab CA。
3. **Inventories → Add → Inventory**。命名 inv-baidu-demo-stg。在 Sources → Add 中命名 git-manual，Source 选 Sourced from a Project，Project 选 ops-ansible，Inventory file 选或输入 inventory/baidu/demo/stg/manual.yml。该库存仅由此来源管理，勾选 Overwrite 和 Overwrite Variables 以同步移除的主机及旧变量。保存后点该 Source 的 Sync。检查 Hosts 只有 bce-demo-stg-01，Groups → pilot 有该成员，主机变量显示真实地址。
4. **Templates → Add → Job Template**。按下表创建两份，Job Type 选 Run，执行环境用 Operator 配套默认 EE。Inventory、Project、Credentials、Playbook、Limit 全部固定。关闭 Privilege Escalation，首次关闭 Prompt on launch、额外变量输入和并发作业。Forks 用 1 即可。
   
   | 名称 | Inventory / Project | Playbook | Credentials / Limit |
   |---|---|---|---|
   | STG-连通检查 | inv-baidu-demo-stg / ops-ansible | playbooks/connectivity.yml | ssh-demo-stg / bce-demo-stg-01 |
   | STG-主机巡检 | 同上 | playbooks/node_report.yml | 同上 |

5. 点 **STG-连通检查 → Launch**，在 Jobs 打开本次作业，点 Run Ansible ping 事件查看返回值 pong。ping 模块验证 SSH 和远端 Python。再点 **STG-主机巡检 → Launch**，看 Show report 事件内的 host、kernel、user 和根分区数据。保存 Job ID、Inventory、Limit、Git revision 与实际主机名做验收记录。

**通过条件**：两次 PLAY RECAP 都列出预期的一台主机，failed=0、unreachable=0；巡检 user=awxops，主机名符合目标。绿色但显示 no hosts matched 或主机数为零，按未通过处理。按团队手册加第二台，复跑两份模板并确认每台都有独立结果。

参考：[AWX Operator 安装](https://ansible.readthedocs.io/projects/awx-operator/en/latest/installation/basic-install.html) · [固定版本源码](https://github.com/ansible/awx-operator/tree/2.19.1) · [自定义 CA](https://ansible.readthedocs.io/projects/awx-operator/en/latest/user-guide/advanced-configuration/trusting-a-custom-certificate-authority.html) · [AWX 用户指南](https://ansible.readthedocs.io/projects/awx/en/24.6.1/userguide/index.html)
