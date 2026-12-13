# Phase 3 千单位测量记录

2026-12-12，Godot 4.7.2 Forward+，高画质，1920×1080，关闭垂直同步。每组采集 600 步，每渲染帧固定一个物理步，按 AB、BA、AB 串行运行。表内为整帧 P95 的中位数及每对差值的中位数，单位 ms。

| 诊断变化 | 完整基线 | 诊断组 | 配对节省 |
|---|---:|---:|---:|
| 移除 Ghost2 视觉子树 | 30.096 | 19.148 | 10.948 |
| 移除已关闭监测的碰撞子树 | 30.958 | 30.952 | 0.006 |
| 停止动画并解除手动 LOD 推进 | 30.906 | 26.474 | 5.514 |
| 停止动画并隐藏视觉 | 29.331 | 20.707 | 8.998 |
| BoxMesh 批量代理 | 31.877 | 19.044 | 12.332 |
| 同时移除视觉及碰撞 | 31.161 | 17.299 | 14.573 |

18 对负载均可比。各组有独立基线，收益不可相加。视觉子树影响超过 8 ms，包含动画、渲染、场景树与 GPU 影响，尚未分离纯 CPU 开销。代理没有蒙皮动画，不能用作 VAT 成绩。未观察到单独删除碰撞结构有实质收益。

移动候选按管理器槽位存储距离、游标和位置，复用原采样与位姿提交。三对模拟 P95 从 14.263 到 13.789，配对节省中位数 0.793，实际单步覆盖 1,000。尚未完成常驻路径运算、稀疏效果集及逐步行为比对，默认关闭。暂不依据这一中间结果决定原生迁移。

## 复现

后续版本增加了前视游标和效果资格检查。首次运行误把无战斗上下文视为必须执行全部效果，千人移动模拟 P95 从 13.862 升至 14.467。修正后重新运行，各行使用独立基线。

| 路径 | 场景 | 模拟 P95 A → B (ms) | 整帧 P95 A → B (ms) |
|---|---|---|---|
| GDScript | 移动 | 12.936 → 12.161 | 29.083 → 28.192 |
| GDScript | 30 塔 | 12.828 → 12.369 | 33.932 → 33.863 |
| 原生预测 | 移动 | 13.090 → 10.031 | 28.910 → 25.846 |
| 原生预测 | 30 塔 | 12.911 → 10.018 | 34.278 → 31.170 |

原生候选沿用 flight_step 构建脚本，依赖本地编译产物。仅在同时传入 --movement-kernel 和 --native-corridor 时加载。单条共享路径的采样常驻原生侧，脚本仍处理资格检查、状态同步、位姿提交、空间索引和动画。两组原生候选通过相对收益门槛，但均未达到绝对预算，保持默认关闭。原始样本分别位于 .godot/m31-corrected 和 .godot/m31-native。

```powershell
python tests/run_pressure.py scale-ladder --scale-mode scale-move --scale-clock single-step --enemy-count 1000 --joint-ablation --output .godot/m30-joint
python tests/run_pressure.py scale-ladder --scale-mode scale-move --scale-clock single-step --enemy-count 1000 --movement-kernel-ab --output .godot/m31-movement
python tests/run_pressure.py scale-ladder --scale-mode scale-move --scale-mode scale-combat --scale-clock single-step --enemy-count 1000 --native-corridor-ab --output .godot/m31-native
python tests/run_pressure.py scale-ladder --scale-mode scale-fullscreen-skill --scale-clock single-step --enemy-count 1000 --combat-kernel-ab --output .godot/m32-layered
python tests/run_pressure.py scale-ladder --scale-mode scale-move --scale-clock single-step --enemy-count 1000 --ghost-vat-ab --output .godot/m33-ghost-cache
python tests/run_pressure.py scale-ladder --scale-mode scale-move --scale-clock free --enemy-count 1000 --ghost-vat-ab --output .godot/m33-free
```

原始数据保存在上述各目录。单次样本的 phase3_passed 独立于原 budget_passed，消融变体不评定正式预算。

## 控制、伤害和 Ghost 表现试验

M3.2 将纯定时单控制的控制租约放入复用槽，保留分组字典、到期堆和事件派发。二次施加前恢复标准结构。简化魔法命中保留独立上下文、暴击和回调，零壳、零盾、零魔抗且未致死时跳过通用防御计算。两者和错帧控制、落雷队列一起测量，不能分别归因。三对施法峰值中位数从 182.959 降至 136.229 ms，控制回调峰值中位数为 13.956 ms。四轮播放 4,000 道，队列归零，控制峰值 15.939 ms。未过门槛，未向冰环和战争践踏推广。

M3.3 固定镜头移动试验使用 96 个近景完整模型，904 个远景实例使用 Ghost 原始网格及 24 帧 Fast_Flying 顶点与法线贴图。双方均启用原生路径预测。单步整帧 P95 从 28.465 降到 19.465 ms，绘制调用 P95 从 1,806 降到 904，GPU P95 从 10.926 升至 11.479 ms。自由帧率整帧 P95 从 50.448 降至 26.896 ms，候选范围 25.824 至 47.385 ms。最差一次平均每帧 1.352 个物理步。仅验证单一运动剪辑与固定分组，尚未验证实战状态切换、交互和视觉一致性，禁止据此推算正式场景帧率。

## 动态分级与 30 塔复测

后续动态模式把移出树的 Ghost2 子树保存在内存中，受控、死亡、选中、悬停和受击闪白时重新挂回。每秒按 60 渲染帧刷新一次距离排序，镜头移动超过 0.5 米时每 15 帧提前检查。普通近景保留 96 个，已在近景的单位享有 10% 距离平方迟滞。驻留内存与启动成本仍需评估。当前仅由测试场景接入，未覆盖其他模型。

两种时钟各三对有效，A、B 均启用原生预测，B 开启动态 VAT。30 塔全部开火。单步整帧 P95 从 34.045 降到 27.230 ms，自由帧率从 80.898 降到 46.352 ms。自由帧率 B 组每帧平均物理步数为 2.143、2.062、2.117，未过 1.15 门槛。早期固定分组结果不能代替动态表现结果。当前 --ghost-vat-ab 使用动态模式。

```powershell
python tests/run_pressure.py scale-ladder --scale-mode scale-combat --enemy-count 1000 --ghost-vat-ab --output .godot/m33-dynamic
```

六项组合回归及 150 步移动对照通过，修复牛模型行走剪辑名和操作栏着色器采样器传参后，无界面日志未出现 ERROR。另用 ghost_vat_transition_smoke.gd 验证 104 个单位中 8 个远景实例的悬停、选中、控制、死亡及实例数变化。未通过性能红线，所有试验默认关闭。

## 动态 VAT 闪白和原生缓冲对照

每行均为 1,000 单位的三对交错样本，表内是两组整帧 P95 中位数，单位为 ms。各行只比较本行两组。实战中 30 座塔均开火。

| 单项变化 | 场景 | 时钟 | A | B |
| --- | --- | --- | ---: | ---: |
| 闪白改用 INSTANCE_CUSTOM.w | 30 塔 | 自由 | 36.789 | 35.768 |
| 同上 | 30 塔 | 单步 | 24.317 | 23.985 |
| 原生填充 VAT 缓冲 | 移动 | 自由 | 28.076 | 20.364 |
| 同上 | 移动 | 单步 | 19.056 | 17.466 |
| 同上 | 30 塔 | 自由 | 35.485 | 33.871 |
| 同上 | 30 塔 | 单步 | 25.344 | 23.522 |

闪白对照中，旧路径每场因闪白回挂 37–59 次，新路径为零。新路径保留了闪白，控制、选中、悬停与死亡仍可恢复完整模型。原生对照两组都使用实例闪白。TDCrowdBuffer 在主线程按对象 ID 读取现有节点的世界变换，填充 12 个变换分量和 4 个自定义分量，每帧整块上传一次。逻辑位置仍由节点提供，尚未取消远景 commit_sample 或空间格更新。正式关卡未启用 VAT。自由帧率和单步都未达到 16.67 ms。

重建原生扩展后运行以下命令。数据保存在本地 .godot 目录。

```powershell
python tests/run_pressure.py scale-ladder --scale-mode scale-combat --enemy-count 1000 --vat-flash-ab --output .godot/m34-flash
python tests/run_pressure.py scale-ladder --scale-mode scale-move --scale-mode scale-combat --enemy-count 1000 --native-crowd-ab --output .godot/m34-buffer
```

## 紧凑移动锁与单次施法上下文

两组均启用紧凑眩晕。移动锁用两列整数保存 ID 和代次，已注册的单位在正常过期时直接释放槽位。遇到同组再次施加时再恢复通用租约。分组索引、Buff 记录和逐目标事件仍在，因此本次对照无法单独估计移动锁改造的收益。

B 组额外启用 --cast-scratch。同一次落雷中，符合条件的普通非致死命中复用上下文与结果。护盾、暴击机会、免疫、回调、监听、追踪、重入等情况回退。三对 AB、BA、AB 工作量和事件状态哈希一致，B 组每场有 1,000 次快速命中。

| 千单位单步峰值的中位数（ms） | A | B |
| --- | ---: | ---: |
| 施法 | 136.942 | 121.735 |
| 伤害结算 | 50.044 | 44.270 |
| Buff 施加 | 64.796 | 67.059 |
| 控制回调 | 16.537 | 16.617 |

四轮连续施法峰值 144.964 ms，控制回调峰值 17.447 ms。每帧上限仍为 12 道，首轮末道等待 83 帧，共请求及启动 4,000 道，队列峰值 1,000，结束为零。未通过 25 / 5 ms 门槛，暂缓冰环、战争践踏迁移。七项组合回归通过，包含旧代次释放、回调持有上下文、落雷顺序、动画及 VAT 切换。

```powershell
python tests/run_pressure.py scale-ladder --scale-mode scale-fullscreen-skill --scale-clock single-step --enemy-count 1000 --cast-scratch-ab --output .godot/m34-final
```
