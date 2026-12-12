# AWX 配置放在哪里，作业使用哪个 Ansible

| 要改什么 | 配置入口 | 本仓库的取值或操作 |
|---|---|---|
| Operator 版本、安装命名空间 | deploy/awx/operator/operator-2.19.1.yaml | 2.19.1、awx |
| Web、任务服务、访问方式 | deploy/awx/instance/awx.yaml 的 spec | 各 1 个副本、ClusterIP、无 Ingress；通过端口转发试用 |
| 数据库地址、身份、TLS | 同命名空间的 awx-baidu-postgres Secret | CR 显式引用；用 postgres-secret.yaml.example 制作真实 Secret，type 为 unmanaged |
| AWX 应用级设置 | UI 的 Settings，或 CR 的 spec.extra_settings | 初次沿用配套默认值。需声明式管理的 Django/AWX 设置可用 extra_settings；由此加载的设置在 UI 可能只读 |
| Git 仓库、Inventory、凭据、作业模板和授权 | AWX UI / API | 存于外部数据库。创建步骤见安装手册，数据库恢复要配套保管 AWX SECRET_KEY |
| Playbook 的 SSH 行为 | ansible.cfg、playbooks/group_vars/all.yml | 启用主机密钥核验，按唯一别名查 ssh/known_hosts |
| Ansible 版本、collections 和 Python SDK | Execution Environment（EE）容器镜像 | 两份内置作业只用 ansible.builtin，选配套 AWX EE。实时云发现的清单来源另选装有 SDK 的 EE |

**谁需要装 Ansible**。AWX 提供 UI、权限、作业调度和日志。实际跑 playbook 的 EE 已含 ansible-core、ansible-runner 和打包的 collections。装好 AWX 并能拉取配套 EE 后，可以直接点 Launch。目标 Linux 主机准备 SSH、相应登录公钥和兼容的 Python 3；只有想在管理机本地执行或校验 playbook 时，才需在那里安装 ansible-core。Jobs 详情可以看到使用的 EE；临时把模板 Verbosity 调到 2，检查实际作业日志的版本信息，或在相同镜像中运行 ansible --version。

管理员改 CR 后运行 `kubectl apply -f deploy/awx/instance/awx.yaml`，由 Operator 重新协调。查看可配置字段用 `kubectl explain awx.spec --recursive`，查看本次部署对象用 `kubectl -n awx get awx awx -o yaml`。镜像、资源 requests 等未在 CR 显式指定的字段沿用该版本的 Operator 默认值。直接改容器内生成的 settings.py 或 Operator 管理的 Deployment 会在重建后丢失。

参考：[AWX Operator 2.19.1 配置](https://github.com/ansible/awx-operator/tree/2.19.1/docs/user-guide) · [AWX 24.6.1 执行环境](https://ansible.readthedocs.io/projects/awx/en/24.6.1/userguide/execution_environments.html)
