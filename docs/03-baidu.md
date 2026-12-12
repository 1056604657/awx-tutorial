# 用百度云 BCC API 拉取主机

此页是可选的**百度云快照**流程。若希望直接在 AWX 点 Sync 调用百度云或火山云 API，见[实时云清单](05-inventory.md)。在能访问百度云 API 的管理机运行 Python 脚本，用对应账号的只读身份分页查询 BCC 实例，将批准试点的实例写入 YAML。通过 MR 后，AWX 从 GitLab 同步该文件。这样二十几个账号可以逐步接入，AWX 默认执行环境无需安装百度 SDK。每次刷新需要重新运行拉取、评审和同步；UI 中的清单反映上次成功同步的版本。

## 1 · 确定查询身份和目标范围

以 demo 项目的 STG 百度云账号、北京地域为例，先从控制台记下一台已打通 SSH 的 **BCC 实例 ID、地域和私网 IP**。在这个账号配置只允许查询 BCC 实例列表的 IAM 身份，向管理员确认实际授予的动作、账号和地域。已有运维账号可协助分配子账号只读凭据。本脚本使用环境变量传入一对 AK/SK；没有实现组织遍历、扮演角色或带 session token 的临时凭据流程。若你们只允许用临时角色，先走手工清单，接入现有身份代理后再启用自动发现。

在 accounts/baidu/demo/stg.json 替换 pilot_ids 中的示例 ID，可指定两个。region 使用该地域端点的缩写，如北京 bj。脚本使用 HTTPS 的 bcc.<region>.baidubce.com；运行前从百度云官方端点列表确认地域可用。切换到其他账号前切换身份及配置文件，分别生成清单。project 和 environment 是本地归属标签，最终用控制台核对实例 ID、内网 IP 与账号归属。

## 2 · 生成并检查快照

仓库根目录，用 Bash 执行。管理机需要 Python 3.10+，可访问 Python 包源和百度 BCC API。先建工作分支。不将 AK/SK 写入 Git、命令参数或 CI 日志。

```bash
git switch -c inventory/demo-stg-bj
python3 -m venv .venv-bce
. .venv-bce/bin/activate
pip install -r tools/baidu/requirements.txt
read -rsp '当前 STG 的 AK: ' BCE_ACCESS_KEY_ID; echo
read -rsp '当前 STG 的 SK: ' BCE_SECRET_ACCESS_KEY; echo
export BCE_ACCESS_KEY_ID BCE_SECRET_ACCESS_KEY
python tools/baidu/snapshot.py accounts/baidu/demo/stg.json inventory/baidu/demo/stg/bcc-bj.yml
# 确认上一条退出码为 0 后继续
unset BCE_ACCESS_KEY_ID BCE_SECRET_ACCESS_KEY
cat inventory/baidu/demo/stg/bcc-bj.yml
```

输出中每个别名形如 bce-demo-stg-bj-i-xxxxx，实例 ID 决定稳定标识，ansible_host 来自 BCC internalIp。脚本只接受批准 ID 的 Running 实例；缺少实例、IP 无效、分页异常或 API 失败会报错，旧文件不会被一次不完整的拉取替换。出现失败先核对账号、region、权限、ID、状态和网络；不要把旧文件当作本次刷新结果。

核对实例列表、私网 IP、账号和数量，为每个**新别名**在 ssh/known_hosts 加入经控制台确认的服务器公钥。目标机按安装手册配置同一环境的登录公钥。安装了 ansible-core 的终端可先执行：

```sh
ansible-inventory -i inventory/baidu/demo/stg/bcc-bj.yml --graph
ansible-playbook -i inventory/baidu/demo/stg/bcc-bj.yml playbooks/connectivity.yml --list-hosts
```

## 3 · 接入 AWX，保留可回退的试点

1. 将账号配置、生成的 bcc-bj.yml 和服务器公钥一起提交 MR。评审关注新增、移除、私网地址变化和是否跨账号。合并后 Sync Project。
2. 新建独立 Inventory：inv-baidu-demo-stg-bcc。Sources → Add → Sourced from a Project，选 ops-ansible 和 inventory/baidu/demo/stg/bcc-bj.yml，开启 Overwrite、Overwrite Variables。点 Sync，检查 pilot 及主机变量，与控制台比对。
3. 复制 STG-连通检查和 STG-主机巡检，Inventory 改为新建的 BCC 库存，保留 ssh-demo-stg，Limit 改为**生成文件里的单个别名**。先 ping，再执行脚本。确认返回的远端主机名和预期相符。之后可将第二个批准 ID 加入配置，重新拉取、评审和同步。
4. 验收后选择一个库存作为该组机器的日常入口，停用旧模板的执行授权，避免重复操作。要下线某个实例，在 pilot_ids 移除其 ID 并重新生成、评审和同步。下线最后一台时，手工提交空的 pilot.hosts 与空纳管列表并停用模板；生成器会拦住意外的空名单。
5. 扩展时按账号和地域分别配置与输出（例如 accounts/baidu/payments/prd-bj.json → inventory/baidu/payments/prd/bcc-bj.yml），不同账号独立运行。后续如需定时发现，可在受保护的 Runner 上按账号注入只读凭据并生成 MR，沿用这里的审核和同步步骤。

参考：[百度智能云 BCC 文档与 API 手册](https://cloud.baidu.com/doc/BCC/index.html) · [百度官方 Python SDK](https://github.com/baidubce/bce-sdk-python) · [BCC 实例字段模型](https://github.com/baidubce/bce-sdk-go/blob/master/services/bcc/api/model.go)
