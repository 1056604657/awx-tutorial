# 新项目如何添加主机

AWX 的 Project 指向 Git 中的 playbook；Inventory 管理主机。多个业务项目可以复用同一个 AWX Project。以 payments 的 STG 为例，先建 Team 与 SSH Machine Credential，再按来源选下面的做法，最后用 Job Template 绑定对应的 Inventory、Project、playbook 和 SSH 凭据。

| 主机从哪里来 | AWX 怎么配 | 新机何时出现 |
|---|---|---|
| 值班人员手工录入 | 建 inv-payments-stg-ui，在 Groups 建 pilot，在组里 Add Host，设 ansible_host 和端口 | 保存后立即出现。具体操作见团队手册 |
| Git 中维护 YAML | Source 选 Sourced from a Project，路径指向该项目的 manual.yml | 更新 Git 后依次 Sync Project、Sync Source |
| 百度 BCC / 火山 ECS 实时 API | 每个云账号、项目、环境和地域建一个 Source，使用下文的可执行 Python 清单脚本 | 点 Sync 或按计划刷新时重新查云 API，自动发现新增的运行中实例 |
| 百度 BCC 快照 | 在管理机运行已有的快照脚本，经 MR 后同步生成的 YAML | 上次快照的内容可由 Git 审计。见百度云快照手册 |

UI 手工库存与云同步库存分开建，示例分别命名 inv-payments-stg-ui、inv-payments-stg-bcc-bj。这样每台机器的增删都有明确来源，Overwrite 的范围也容易核对。

## 1 · 准备有云 SDK 的清单执行环境

由平台组在能拉取基础镜像的构建机操作。以下地址换成集群能拉取的私有镜像地址；构建只要做一次，各账号共用。镜像中没有云密钥。

```bash
IMAGE=registry.example.com/ops/awx-cloud-inventory:1
docker build -t "$IMAGE" deploy/inventory-ee
docker run --rm --entrypoint python3 "$IMAGE" -c 'import baidubce, volcenginesdkecs, yaml'
docker push "$IMAGE"
```

AWX → Execution Environments → Add，命名 cloud-inventory-ee，Image 填上述地址；私有仓库按需关联 Container Registry 凭据。**Inventory Source** 选此 EE。用于 ping 和巡检的 Job Template 可继续用默认 AWX EE。

## 2 · 让 AWX 保管云凭据

以管理员身份进入 Administration → Credential Types → Add，创建 Cloud inventory AK/SK。Input configuration 填：

```yaml
fields:
  - id: access_key
    label: Access key
    type: string
  - id: secret_key
    label: Secret key
    type: string
    secret: true
required: [access_key, secret_key]
```

Injector configuration 填：

```yaml
env:
  CLOUD_ACCESS_KEY: "{{ access_key }}"
  CLOUD_SECRET_KEY: "{{ secret_key }}"
```

在 Resources → Credentials 选此类型，为每个目标账号创建独立只读凭据。百度凭据需能列举指定地域的 BCC，火山凭据需能调用 ECS DescribeInstances。该版本入口使用 AK/SK；跨账号先取得目标账号的查询身份。运维账号的私网连接、SSH 私钥和 Git 拉取凭据各有独立用途。

## 3 · 点 Sync，从 API 获取 Hosts

1. 确认 GitLab 分支包含有执行位的 tools/cloud_inventory.py，并已在 AWX Sync Project 成功。新建一个空 Inventory，Sources → Add → Sourced from a Project，选择该 Project，Inventory file 输入 **tools/cloud_inventory.py**；Execution Environment 选 cloud-inventory-ee；Credentials 加入该账号的 Cloud inventory 凭据。
2. Source Variables 按下面两组之一填写。项目标签决定主机别名；能看到哪些实例由**实际凭据和地域**决定。两种云分别使用独立 Source。首轮可将 PILOT_INSTANCE_IDS 留空字符串，再根据首次发现结果选择一两台。该字段接受逗号分隔的真实实例 ID。
3. 确认库存只由该来源维护后启用 Overwrite、Overwrite Variables，保存，点 Sync。在同步作业检查 Successful 和导入数量。打开 Groups → cloud_discovered 对照控制台核对实例和私网 IP。需要定时刷新时在此库存来源的 Schedules 添加频率，如每小时。
4. 对网络已通的实例，填入 PILOT_INSTANCE_IDS、保存、再 Sync，在 pilot 组确认成员。为这些别名配置经核实的服务器公钥，在目标机授权 Machine Credential 的登录公钥，复制 STG 模板并把 Limit 指到一个真实别名。先跑 ping，再跑巡检。以后在同账号同地域新增运行中的机器，下次同步会自动进入 cloud_discovered；两个试点 playbook 都只选择 pilot 组。

**百度云北京**

```yaml
CLOUD_PROVIDER: baidu
CLOUD_PROJECT: payments
CLOUD_ENVIRONMENT: stg
CLOUD_REGION: bj
PILOT_INSTANCE_IDS: ""
ANSIBLE_INVENTORY_ANY_UNPARSED_IS_FAILED: "true"
```

**火山引擎北京**

```yaml
CLOUD_PROVIDER: volcengine
CLOUD_PROJECT: payments
CLOUD_ENVIRONMENT: stg
CLOUD_REGION: cn-beijing
PILOT_INSTANCE_IDS: ""
ANSIBLE_INVENTORY_ANY_UNPARSED_IS_FAILED: "true"
```

脚本分别处理 BCC marker、ECS NextToken，只输出运行中实例的内网 IPv4；火山云取主网卡 PrimaryIpAddress。若纳管 ID 已停机或消失，同步会失败以提醒核对，确认退役后从纳管列表中移除再同步。遇到 ModuleNotFoundError 先检查来源选用的 EE，鉴权失败检查账号、地域、只读权限和时钟，超时检查该执行环境到云 API 的出口。AWX 创建主机记录后，还须从实际作业网络验证 SSH。

参考：[AWX 项目型 Inventory Source](https://ansible.readthedocs.io/projects/awx/en/24.6.1/userguide/inventories.html) · [百度 BCC SDK](https://github.com/baidubce/bce-sdk-python) · [火山引擎 Python SDK](https://github.com/volcengine/volcengine-python-sdk)
