# AWX 批量运维 · GitLab 起步仓库

**首次目标**：同事用个人账号登录 AWX，在一个项目的 STG 环境选中一台 Linux 主机，运行连通性检查和只读巡检，然后加入第二台做串行批处理。示例中的 demo、地址和实例 ID 都需要替换。PRD、PLF 清单初始为空。

**首次使用从这里开始 → [从空白管理机到两台 STG 主机批量巡检](docs/00-start.md)**

在这里按顺序完成 Ansible 安装、GitLab 导入、生成 SSH 密钥和两台主机授权。命令行验证后，按手册部署 AWX，选择手工点 Launch 或用 `-e run_smoke=true` 自动运行并核对两台主机结果。手工清单、百度 BCC 和火山 ECS 使用同一对巡检模板。

[部署文件清单及初始化](deploy/README.md) · [完整手工安装步骤](docs/01-install.md) · [团队加机与脚本操作](docs/02-operations.md)

## 从命令行运行同一个 playbook

仓库根目录就是 Ansible 项目。命令行从这里读取 `ansible.cfg`，用 `-i` 选择 `inventory/` 下的清单，执行 `playbooks/` 下的入口，并从 `roles/` 加载角色。AWX 的 Job Template 选择同一个 playbook，在界面上绑定 Inventory 和 Machine Credential。只做命令行测试时，有 Ansible 和 SSH 客户端的 Linux 管理机就够了，无需部署 AWX、Kubernetes 或 PostgreSQL。

```bash
git clone https://github.com/1056604657/awx-tutorial.git
cd awx-tutorial
# 写入真实主机数据前，按首次使用手册把 origin 切换到私有 GitLab。
ansible --version
```

1. 确认上一步的 `config file` 指向刚克隆的 `ansible.cfg`。编辑 [STG 手工清单](inventory/baidu/demo/stg/manual.yml)，保留 `pilot` 组和示例别名 `bce-demo-stg-01`，把 `ansible_host`、`ansible_port` 换成目标机的真实地址和端口。
2. 确认管理机能连目标端口、目标机有兼容的 Python 3，并已把登录公钥加入目标用户的 `~/.ssh/authorized_keys`。将经控制台核实的**服务器主机公钥**按 `bce-demo-stg-01 ssh-ed25519 公钥内容` 加入仓库的 [ssh/known_hosts](ssh/known_hosts)。首次配密钥可跟随[安装手册第 4 节](docs/01-install.md)。
3. 在仓库根目录执行以下命令。把用户名和私钥路径换成实际值；带口令的私钥可先用 `ssh-add "$login_key"` 加载到已启动的 ssh-agent。

```bash
inv=inventory/baidu/demo/stg/manual.yml
target=bce-demo-stg-01
login_user=awxops
login_key="$HOME/.ssh/awx_demo_stg"

ansible-playbook -i "$inv" playbooks/connectivity.yml --limit "$target" --list-hosts
ansible-playbook -i "$inv" playbooks/connectivity.yml --limit "$target" -u "$login_user" --private-key "$login_key" -v
ansible-playbook -i "$inv" playbooks/node_report.yml --limit "$target" -u "$login_user" --private-key "$login_key"
```

第一条应只列出目标别名，第二条应返回 `pong`，第三条会输出远端主机名、用户名和磁盘信息。之后在 AWX 里选择这两个 playbook 即可复用；还要确认 AWX 执行节点也能通过 SSH 连到目标机。

## 百度云 PostgreSQL 的地址、账号、密码填在哪里？

打开 [postgres-secret.yaml.example](deploy/awx/instance/postgres-secret.yaml.example)。在有 kubectl 的管理机、仓库根目录，首次运行以下命令生成本地配置文件。已生成过则直接编辑，已有值会保留。

```bash
pg_file=deploy/awx/instance/postgres-secret.yaml
(umask 077; test -e "$pg_file" || cp "${pg_file}.example" "$pg_file")
vi "$pg_file"
```

| 本地文件中的字段 | 应填的值 |
|---|---|
| `stringData.host` / `port` | 百度云 PostgreSQL 的内网可写端点域名、端口；host 只填域名，端口单独填，如 `"5432"` |
| `stringData.database` | DBA 为 AWX 准备的数据库名 |
| `stringData.username` / `password` | 有权在该库执行迁移的数据库用户名、密码 |

GitHub 只保存样例；填有真实密码的 `postgres-secret.yaml` 已列入 .gitignore。安装 Operator、创建 awx 命名空间后，按[安装手册第 3 节](docs/01-install.md)先应用这个 Secret，再应用 [awx.yaml](deploy/awx/instance/awx.yaml)。两者通过 Secret 名称 `awx-baidu-postgres` 关联。

## AWX 操作手册

| 你要做的事 | 从这里开始 | 完成标志 |
|---|---|---|
| 安装 AWX、接 GitLab、跑第一台 | [从零安装与首次验收](docs/01-install.md) | Jobs 有两条成功记录，能看到远端用户名和主机名 |
| 给同事授权、加机器、加脚本、查失败 | [团队操作手册](docs/02-operations.md) | 普通同事能运行指定模板，变更可追到 Git 提交 |
| 接百度云外部 PostgreSQL、找 AWX 配置和 Ansible | [配置与执行环境](docs/04-awx-config.md) | 核对数据库 Secret、CR 和作业 EE |
| 新建项目，手工加机器或实时查询百度云 / 火山云 | [新项目清单接入](docs/05-inventory.md) | 点 Sync 后看到云主机，运行模板仅选 pilot |
| 让百度云 API 生成快照清单 | [百度云接入](docs/03-baidu.md) | 拉取指定账号的 BCC，评审清单后在 AWX 同步并复测 |

## 系统怎么配合

GitLab 存作业定义、已核对的服务器公钥和清单。AWX 的 **Project** 拉取指定分支，**Inventory** 提供本次可选的机器，**Machine Credential** 提供 SSH 登录身份，**Job Template** 把这三者与一个 playbook 绑在一起。点 Launch 后，Ansible 在 AWX 的执行环境（EE）中通过 SSH 操作目标，结果回到 Jobs。被管机需要 SSH 和兼容的 Python 3，无需安装 AWX 或 Ansible。

云 API 发现和 SSH 执行是两条链路。运维账号拥有跨账号的云管理权限，可以帮助取得或配置各账号的只读身份；目标机私网路由、安全组、系统用户及登录公钥仍须逐一就绪。实时清单可以发现整个账号在该地域的运行中实例，试点作业只执行 pilot 组。

## 仓库布局

```text
.gitlab-ci.yml                         # 基础校验，有 GitLab Runner 时自动运行
ansible.cfg                            # SSH 校验、并发、角色查找路径
deploy/install.sh                      # 安装 AWX 并等待实例就绪
deploy/awx/operator/                   # 固定版本控制器、CRD 与授权资源
deploy/bootstrap/                      # 每个环境的 AWX 参数、初始化与作业验收
deploy/awx/instance/awx.yaml           # AWX 实例、外部 PostgreSQL Secret 引用与副本数
deploy/awx/instance/postgres-secret.yaml.example  # 百度云数据库连接模板
accounts/baidu/demo/stg.json           # 项目、环境、地域、纳管实例 ID
inventory/
  baidu/demo/{stg,prd,plf}/manual.yml  # 每个项目的三个账号分开维护
  volcengine/README.md                  # 火山 ECS 动态来源配置
playbooks/
  connectivity.yml                     # SSH 与远端 Python 验证
  node_report.yml                      # UI 选择的巡检入口
  group_vars/all.yml                   # 两个 playbook 共用 SSH 信任设置
roles/node_report/
  tasks/main.yml                       # 执行与回显
  files/node_report.sh                 # 随角色传到目标主机的脚本
ssh/known_hosts                        # 已核对的服务器公钥，以主机别名索引
tools/prepare-target.sh                # 在目标机创建用户并授权登录公钥
tools/validate.sh                      # 本地和 CI 共用的解析与语法检查
deploy/inventory-ee/Dockerfile          # 运行云发现脚本的执行环境
tools/cloud_inventory.py                # AWX 直接同步 BCC / ECS
tools/baidu/{snapshot.py,requirements.txt}
docs/                                  # 安装、日常操作、云清单接入
```

每增加一个项目，复制 demo 的目录结构；每个「云厂商 × 项目 × 环境」绑定独立 AWX Inventory 和 Machine Credential。首次只创建 STG 对象。跨环境复用 playbook 和角色，环境差异放到对应清单的组变量或主机变量中。需要复用同一组配置任务时，在角色下增加 defaults、templates 或 handlers。
