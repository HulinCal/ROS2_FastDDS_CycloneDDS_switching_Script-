# ROS2 Fast DDS / Cyclone DDS 一键切换脚本

`switch_dds.sh` 是一个用于在 ROS2 环境中一键切换 Fast DDS 与 Cyclone DDS 的 Shell 脚本。脚本会自动修改 `~/.bashrc` 中的 `RMW_IMPLEMENTATION` 配置项，切换后自动执行 `ros2 doctor` 校验环境有效性，并提供测试节点验证通信发现能力。

## 环境要求

- ROS2 (已在 Jazzy 版本测试通过)
- 已安装 `rmw_fastrtps_cpp` 与 `rmw_cyclonedds_cpp` 依赖包
- 已安装 `demo_nodes_cpp` (用于通信验证环节)

若依赖缺失，可执行以下命令安装：

```bash
sudo apt update
sudo apt install ros-${ROS_DISTRO}-rmw-fastrtps-cpp \
                 ros-${ROS_DISTRO}-rmw-cyclonedds-cpp \
                 ros-${ROS_DISTRO}-demo-nodes-cpp
```

## 基本功能

| 子命令 | 功能说明 |
|--------|----------|
| `check`   | 前置准备：执行 `apt list --installed \| grep rmw` 校验 rmw 依赖包安装状态，并校验 `.so` 动态库文件是否存在 |
| `fast`    | 切换到 Fast DDS (`rmw_fastrtps_cpp`)，自动写入 `~/.bashrc`，并执行 `ros2 doctor` 校验环境 |
| `cyclone` | 切换到 Cyclone DDS (`rmw_cyclonedds_cpp`)，自动写入 `~/.bashrc`，并执行 `ros2 doctor` 校验环境 |
| `status`  | 查看当前生效的 RMW 实现名称、`~/.bashrc` 中的配置项以及 DDS 类型 |
| `verify`  | 验证环节：启动 `demo_nodes_cpp talker` 测试节点，通过 `ros2 topic list` 确认节点可正常发现通信，并接收一条 `/chatter` 消息 |
| `help`    | 显示帮助信息 |

### 切换功能特性

- 自动备份 `~/.bashrc` 至 `~/.bashrc.dds_bak`
- 使用标记块 (`# >>> DDS switcher managed >>>`) 管理配置，切换时自动清理旧块，不会累积重复项
- 切换后自动执行 `ros2 doctor --report` 输出当前 middleware 名称
- 支持 `source` 方式执行，使当前终端立即生效

### 验证环节特性

- 启动 `talker` 节点并通过 `ros2 topic list` 发现 `/chatter` 话题
- 通过 `ros2 node list` 确认节点发现
- 通过 `ros2 topic echo /chatter --once` 确认数据通信
- 输出当前生效的 RMW 实现名称
- 自动清理测试进程 (进程组 + 可执行路径兜底)

## 使用方法

### 1. 前置准备：校验依赖

```bash
./switch_dds.sh check
```

### 2. 切换 DDS 实现

```bash
# 切换到 Fast DDS
./switch_dds.sh fast

# 切换到 Cyclone DDS
./switch_dds.sh cyclone
```

若希望当前终端立即生效（无需新开终端），推荐使用 `source` 方式：

```bash
source ./switch_dds.sh fast
source ./switch_dds.sh cyclone
```

> 注意：以普通方式执行脚本时，脚本内部会使用新值运行 `ros2 doctor`，但当前终端的环境变量不会改变。请执行 `source ~/.bashrc` 或使用 `source` 方式运行脚本使当前终端生效。新开的终端将自动加载新配置。

### 3. 查看当前状态

```bash
./switch_dds.sh status
```

输出示例：
```
========== 当前 DDS / RMW 实现状态 ==========
  ROS_DISTRO          = jazzy
  RMW_IMPLEMENTATION  = rmw_cyclonedds_cpp
  ~/.bashrc 配置      = rmw_cyclonedds_cpp
  当前 DDS 类型       = Cyclone DDS (Eclipse)
```

### 4. 验证通信发现

```bash
./switch_dds.sh verify
```

脚本会自动完成以下流程：
1. 从 `~/.bashrc` 加载已配置的 RMW 实现
2. 启动 `talker` 测试节点（后台）
3. 执行 `ros2 topic list` 确认发现 `/chatter` 话题
4. 执行 `ros2 node list` 确认节点发现
5. 执行 `ros2 topic echo /chatter --once` 接收一条消息
6. 清理测试进程并输出当前生效的 RMW 实现名称

### 5. 显示帮助

```bash
./switch_dds.sh help
```

## 典型工作流

```bash
# 1. 校验依赖
./switch_dds.sh check

# 2. 切换到 Fast DDS 并验证
./switch_dds.sh fast
./switch_dds.sh verify

# 3. 切换到 Cyclone DDS 并验证
./switch_dds.sh cyclone
./switch_dds.sh verify

# 4. 查看当前状态
./switch_dds.sh status
```

## 脚本说明

- 脚本以 `set -euo pipefail` 严格模式运行，加载 ROS2 setup.bash 时会临时关闭 `set -u` 以避免未定义变量报错
- 脚本会自动检测 ROS_DISTRO，若未设置则从 `/opt/ros` 推断
- `~/.bashrc` 中的 ROS2 setup source 行若缺失会自动补充
- 验证环节使用 `setsid` 在独立进程组中运行 talker，确保清理时能整组终止
