# 团队日常操作

第一次部署请从[仓库首页](../README.md)开始。A、B 是试点机器。这里从同事接手后的第一次执行讲起。

## 正式使用前

1. **给团队一个固定入口。** 试点的端口转发随终端关闭而结束。请平台管理员用现有内网域名和 TLS 证书，将 HTTPS Ingress 指向 awx 命名空间的 awx-service 端口 80，验证登录和 Jobs 实时输出。
2. **验证恢复。** DBA 备份百度云 PostgreSQL，平台管理员在密钥库备份 awx-secret-key 和数据库连接凭据。用隔离环境验证能恢复模板、解密凭据并跑通一次 STG 连通检查。
3. **建立首个正式项目。** 从下方“从一套 STG 扩展到多个账号”开始。给项目 STG 建独立的登录密钥和清单。试点用的 machine-a、machine-b 和 awx_pilot 私钥只供测试。
4. **用普通账号验收。** 让一名同事从正式入口登录，确认能执行授权的模板、查看输出，再按同样方式接入其他同事。

## 谁用什么权限

平台管理员维护 AWX、实例组、凭据和模板；项目维护者向 GitLab 提 MR，评审者检查主机范围、脚本行为和输出。给执行同事建个人账号，加入项目对应的 Team，在指定 Job Template 的 Access 页添加该 Team 的 Execute 角色；让一名普通成员实际登录，确认能启动 STG 模板并查看自己的作业结果。PRD 模板单独授权，GitLab main 使用保护分支与代码评审。能修改 playbook 的人能影响使用对应 Machine Credential 的目标机，应只让受信任的维护者合并。

使用自动初始化的环境，请同时更新本地 site.yml 的 additional_hosts 或 pilot_instance_ids。下一次初始化会据此生成模板 Limit。自动复测命令见[管理员参考](advanced.md)。

## 值班同事运行一次巡检

1. 打开 Templates，核对模板名里的项目和环境。在详情确认 Inventory 和 Limit，对照本次工单的主机。
2. 对新接入机器先运行连通检查，点开每台主机的事件；通过后运行巡检。
3. Jobs → 本次 Job → Output 找到 Show report 和 PLAY RECAP。把 Job ID、Git 提交、操作人、主机范围和失败主机记入工单。若执行到中途失败，先看已经成功的机器，再决定是否只重跑失败主机。写操作需要核对副作用和回滚方法。

## 设置定时巡检

在已验收的巡检模板下选 Schedules → Add，明确时区、开始时间和频率。首次触发后到 Jobs 核对运行主机和结果。Inventory Source 的 Schedule 只负责更新清单。

## 加一台机器

为每个新环境单独运行 `ssh-keygen -t ed25519 -f ~/.ssh/awx_payments_stg`。用管理员账号将对应 .pub 和 tools/prepare-target.sh 复制到目标机，执行 `sudo bash prepare-target.sh payments-stg-01 < awx_payments_stg.pub`。在可信通道核实输出的服务器指纹，把以别名开头的最后一行加进私有仓库 ssh/known_hosts。将本环境的私钥、口令和登录用户名 awxops 配到 AWX Machine 凭据。

新项目可以手工维护主机，也可以在 AWX 点 Sync 直接调用百度云或火山云 API。建来源、挂凭据、定时刷新的步骤见[新项目清单接入](advanced.md)。

**Git 管理清单（首选）**：在目标机授权该环境的登录公钥，核对服务器公钥并加入 ssh/known_hosts。编辑对应 manual.yml，例如在 pilot.hosts 下与第一台并列加入：

```yaml
        payments-stg-02:
          ansible_host: 192.0.2.12  # 换成真实地址
          ansible_port: 22
```

提 MR，确认项目、环境、别名、端口和 IP。合并后在 AWX **先 Sync Project，再 Sync Inventory Source**。点 Hosts 和 pilot 核对清单。管理员复制单机连通模板，把 Limit 改为 payments-stg-02 验证；两台均通过后，把两份试点模板的 Limit 改为 `payments-stg-01,payments-stg-02`。作业按 serial: 1 逐台运行，遇到失败停止下一批。删除主机时也走 MR 和同步，并从模板 Limit 移除别名；退役时一并撤销登录授权和信任记录。

**直接在 UI 手动加**：新建独立 Inventory，如 inv-baidu-payments-stg-ui。进入 Groups → Add 建 pilot，再在该组的 Hosts 页 Add New Host（或先在 Inventory 的 Hosts 新建，再在组内 Add Existing Host）。Name 用唯一别名，Variables 如下。此库存由 UI 维护，不配置覆盖式 Project Source。

```yaml
ansible_host: 192.0.2.12
ansible_port: 22
```

照常安装登录公钥，将以该别名索引的服务器公钥合入 Git 并 Sync Project。复制模板并让它使用这个 Inventory、同环境 Machine Credential 和该别名的 Limit。UI 加机无需改 Git 清单。团队应明确每份库存的维护人，避免同台机器长期在两个来源更新。

## 增加一个巡检脚本

例如接入一个只读磁盘用量脚本 disk_usage。仓库根目录执行：

```sh
git switch -c feature/disk-usage
cp -R roles/node_report roles/disk_usage
mv roles/disk_usage/files/node_report.sh roles/disk_usage/files/disk_usage.sh
cp playbooks/node_report.yml playbooks/disk_usage.yml
```

1. 把 roles/disk_usage/files/disk_usage.sh 的内容改成团队脚本，保留正确的 shebang。例如用 `#!/bin/sh`、`set -eu` 和 `df -Pk /` 三行。目标机需要相应解释器和命令。失败应返回非零退出码，stdout 和 stderr 会进入 AWX 记录。
2. 在 roles/disk_usage/tasks/main.yml 把 script 指向 disk_usage.sh，把任务名、输出字段改成容易识别的名称。只读脚本可保留 changed_when: false；写操作应正确报告 changed，先制定幂等、备份及回退方案，并单独建模板。脚本需要参数时，固定参数或为有限选项建 Survey 并校验取值，避免把任意输入拼进 shell。
3. 把 playbooks/disk_usage.yml 的 role 改成 disk_usage，play 名改成「读取磁盘用量」，保留 hosts: pilot、serial: 1 和 become: false。
4. 在项目根目录运行以下校验。GitLab 有 Docker/K8s Runner 且能拉取 Python 镜像和依赖时，提交也会运行同一检查。仓库固定的 ansible-core 版本用于基础校验，实际执行版本以 AWX Job 的 EE 为准。

   ```sh
   python3 -m venv .venv
   . .venv/bin/activate
   pip install ansible-core==2.17.14
   sh tools/validate.sh
   ansible-playbook -i inventory/baidu/demo/stg/manual.yml playbooks/disk_usage.yml --list-hosts
   ```

5. 提交、推送分支、创建 MR。合入 main 后 Sync Project，复制巡检 Job Template，选新的 playbooks/disk_usage.yml，固定 Limit 到一台 STG 机器。Launch，检查输出、主机数和退出状态，再逐步扩范围。要回退脚本，revert 对应提交，合并、Sync Project，检查 revision；脚本已对机器做的修改需另行回退。

## 从一套 STG 扩展到多个账号

| 层级 | 示例 | 维护方式 |
|---|---|---|
| 项目 | baidu/payments | 在 inventory/baidu 下按 demo 建空目录，修改清单和别名，建相应 Team |
| 账号环境 | payments/stg、payments/prd、payments/plf | 每个目录使用独立 Inventory、限权的 SSH 身份、模板权限与云只读身份 |
| 地域 | bj、gz | 手工清单用唯一别名；API 每个地域生成单独文件，按地域建 Source，来源范围互斥 |
| 生产变更 | PRD 模板 | 独立模板、固定库存和目标范围，先单机验证，再串行小批运行。需要审批时可在 Workflow 中加 Approval 节点 |
| 重叠私网 | 两个 VPC 都有 10.0.0.8 | 使用各自能路由到正确 VPC 的执行实例组或网络入口；模板固定 Instance Group，必要时勾选 Prevent Instance Group Fallback，并用唯一 HostKeyAlias 核验目标 |

云账号本身不能转发 SSH。若只通到运维 VPC，应请网络团队先打通一个 STG 子网，或把执行节点放在已连通的网络区域；用 Job 的实际执行位置验收。新增火山云时复用 Inventory 命名和角色，在清单来源选择 volcengine 和该账号只读凭据即可。

## 现场排错

| Jobs / UI 现象 | 下一步 |
|---|---|
| Project sync 返回 401 或证书错误 | 检查 Source Control 凭据用户名、Deploy Token 有效期/read_repository 权限、CA 和分支。点 Sync 查看实际提交 |
| 同步后少机器 / no hosts matched | 先核对 Project revision，再核对 Source 文件与同步时间、pilot 的组成员、Limit 拼写；检查是否选错了 Inventory |
| UNREACHABLE / timed out | 查 Job 的实例组和执行节点，核对该出口的 DNS、路由、ACL、安全组、SSH 端口和目标机防火墙；办公电脑能通只验证了办公网路径 |
| Host key verification failed | 从可信通道查目标机 host key，核对别名和 Git revision；重装或 IP 复用要重新确认服务器身份 |
| Permission denied (publickey) | 对照 Machine Credential 用户、私钥和口令，检查对应用户的 authorized_keys、home/.ssh 属主权限、sshd 日志 |
| Ping 报 Python 错误 | 在目标机确认 python3 存在及版本与 EE 的 ansible-core 兼容；自定义路径可在该机变量中设置 ansible_python_interpreter |
| 巡检失败但 ping 成功 | 查看 Job 的 rc 和 stderr、脚本解释器、远端临时目录执行权限及依赖命令 |
| 脚本没有更新 | 检查 MR 是否已合并、Project 是否 Successful、Job 的 SCM revision、模板所选 playbook |
