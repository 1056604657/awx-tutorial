# AWX 批量运维 · GitLab 起步仓库

**首次目标**：同事用个人账号登录 AWX，在一个项目的 STG 环境选中一台 Linux 主机，运行连通性检查和只读巡检，然后加入第二台做串行批处理。示例中的 demo、地址和实例 ID 都需要替换。PRD、PLF 清单初始为空。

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
deploy/awx/operator/kustomization.yaml # 在集群安装固定版本控制器
deploy/awx/instance/awx.yaml           # AWX 实例、外部 PostgreSQL Secret 引用与副本数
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
tools/validate.sh                      # 本地和 CI 共用的解析与语法检查
deploy/inventory-ee/Dockerfile          # 运行云发现脚本的执行环境
tools/cloud_inventory.py                # AWX 直接同步 BCC / ECS
tools/baidu/{snapshot.py,requirements.txt}
docs/                                  # 安装、日常操作、云清单接入
```

每增加一个项目，复制 demo 的目录结构；每个「云厂商 × 项目 × 环境」绑定独立 AWX Inventory 和 Machine Credential。首次只创建 STG 对象。跨环境复用 playbook 和角色，环境差异放到对应清单的组变量或主机变量中。需要复用同一组配置任务时，在角色下增加 defaults、templates 或 handlers。
