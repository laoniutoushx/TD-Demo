# M4 runtime measurements

The enabled experiments still require a development build of the native extension.
Use the build command in [M3 validation](m3_validation.md) before measuring.
Keep the renderer, driver and active window stable. Run one experiment at a time.

```powershell
python tests/run_pressure.py scale-ladder --m4-ab churn --frame-trace --output .godot/m4-churn-ab
python tests/run_pressure.py scale-ladder --m4-ab shadows --frame-trace --output .godot/m4-shadows-ab
python tests/run_pressure.py scale-ladder --m4-ab spatial --frame-trace --output .godot/m4-spatial-ab
python tests/run_pressure.py scale-ladder --m4-ab joint --frame-trace --output .godot/m4-joint-ab
python tests/test_m4_trace.py
```

The M4 comparisons use the combined M3 movement configuration as A. Each
experiment uses three pairs per clock in AB, BA, AB order. The joint option
here measures the three movement and rendering changes in the 30-tower
fixture. The full M3 lightning ladder and the ten-minute campaign gate
remain separate.

## Runtime churn

The fixture replaces one of 1,000 live prototype enemies every five ticks,
starting at tick one. It transfers path progress and recycles the render slot.
It exercises logical retirement, manager removal and fresh actor construction.
It does not measure combat kills, splitters, summons or campaign rewards.

With `--incremental-corridor`, native motion rows follow the manager's swap
removals. During reverse traversal only removal of the current invalid row is
safe for incremental compaction. Reentrant structural edits invalidate pending
predictions. The runner requires 120 replacements, 120 adds, 120 removes and
zero full corridor rebuilds during measurement.

## Development measurements

Forward+ at 1920 × 1080, high quality. Each entry is the median P95 frame
interval across three runs in ms. Each individual run must pass the gates.

| Experiment | Free A | Free B | Single step A | Single step B |
| --- | ---: | ---: | ---: | ---: |
| Churn | 35.898 | 16.941 | 36.334 | 16.610 |
| Native shadows | 17.254 | 17.133 | 16.256 | 15.785 |
| Spatial query | 17.165 | 16.447 | 16.344 | 15.569 |
| Three options together | 17.059 | 16.867 | 16.127 | 15.291 |

Each experiment had six comparable pairs. The churn baseline rebuilt the corridor
240 times per run. B rebuilt it zero times. All free-clock B samples in both
initial sets missed 16.67 ms. All single-step B samples met that budget.

Native radius filtering ran on 3,632 buckets per sample. It preserved the
original bucket order and reduced median free-clock targeting P95 from 2.400
to 1.139 ms. Spatial alone passed all six samples. The combined configuration
had free-clock P95 values of 16.840, 17.045 and 16.867 ms. All 30 towers fired.
Native shadows remain experimental. The full configuration is still gated.

## Trace checks

Run `python tests/m4_trace.py <sample.bin>` to examine frame intervals, the
ten slowest frames and associated counters. Timestamps are taken on the
process-frame signal. Render server counters can lag submission. A physics
sample accumulates into the next recorded render frame. The final physics
tick can occur after the last render frame of a fixed-tick run.

The binary format starts with a single JSON header line followed by rows of
little-endian doubles. A wrapped ring, missing frames, invalid measurements
or truncation invalidate the capture. `--check-soak-timing` checks the duration,
clock rate, steps per frame, nearest-rank percentiles and maximum interval.
Workload, renderer, Release build identity and behavior require separate checks.

## 正式关卡与资源准入进度

当前未验收，禁止把实验开关视为默认运行结果。制作规则、提交单和放行步骤见[资源接入规范](content_onboarding.md)。运行 `python tests/check_m4_content.py --output .godot/content-check --negative-test`。本轮首次检查发现 32 份幽灵配置含不存在的攻击与释放动作，已清空可选字段。另修复第一关第 16～20 波的行走剪辑，以及分裂与召唤的外观继承。正例扫描 245 文件、60 波、120 个引用、13 种敌人模型。故障注入报告缺失行走剪辑并返回 1。9 条既有 UID 回退警告仍须跟踪。模型报告已包含皮肤绑定、顶点、三角形、表面、材质、颜色贴图尺寸和实际动画库。

### 测试场景

从 Main 启动第一关，固定种子 20260401，自动选卡，沿路径三段各布置十种塔的各一座，选择、悬停、平移与缩放镜头。使用独立波次副本，前 10 波普通及精英数量乘 3，之后乘 20，Boss 数量不变。测试人口上限按目标数乘 3 容纳加权人口。通过原刷怪器按实际活敌数控制供给，预热每物理步最多 3 名，测量每步最多 64 名，原版刷怪器无准入回调。分裂与召唤不占回调配额。沿用生产战斗、掉落、终点、输赢规则，未证实可持续 600 秒。阶段性失败也应保留日志。早期入口集中塔阵作为密度极端样本，不能与沿路塔阵直接计算加速比。

### 诊断记录

- `.godot/m4-paced64.bin` 入口集中，固定步 headless 600 tick 产生 532384 次伤害，最低活敌 11。目标人口覆盖 89.35%。沿路塔阵 `.godot/m4-road.bin` 覆盖 95.67%，最低 203，退出时报 dummy renderer 材质错误。二者都不作图形验收。
- `--campaign-vat` 预热六种普通模型，狼和恶魔按原模型回退。全场复用 96 个近景名额，每帧采样 1/15 的距离，分帧处理切换。多模型仅接入测试入口。选中、控制、死亡以及退出恢复有待完整回归。
- `--native-holds` 为远景普通敌人保留暂停姿态行。测试 `tests/m4_native_holds_smoke.gd` 覆盖停步、恢复、过期代次与提交中断。落雷 headless 事件摘要一致，解晕步移动 13.313 → 1.417 ms。首次分组后 98 次通知，最大 742 个目标。最近一次 `.godot/m4-control1.out` 施法 112.87、伤害 39.30、Buff 申请 59.18、到期 25.07、控制回调 17.96 ms，全部未达标。属于诊断，未跑正式三对。
- `.godot/m4-game-01` Windows 开发版、RTX 3060、Forward+ 高画质、1920×1080、关闭垂直同步。复跑使用下方命令。604 tick 仅 76 个渲染帧，86.719 s，平均 7.947 步，P95 2502.045 ms，最大 3043.208 ms。96.05% 帧人口在 950～1050，1994 击杀和补位，84 次技能，231436 次伤害，227167 次规则事件，3110 次 Buff 到期。最慢帧技能 2677.782 ms，包含伤害 1661.811 ms。GPU 峰值 126.491 ms，绘制调用峰值 6805，队列峰值 2258。原始 JSON 的 failures 仅评估短测负载，帧时严重失败。随后已修正短测判定并追加逐帧工作量列。长测必须使用新记录器。

```powershell
python tests/run_m4_campaign.py --output .godot/m4-game-repeat -- --movement-kernel --native-corridor --native-crowd-buffer --pose-authority --sparse-effects --vat-controls --combat-batch --batch-sky-lightning --prepare-strike-hits --batch-simple-hits --cast-scratch --timed-control-store --flat-unit-control --reuse-hit-traits --native-ranges --incremental-corridor --native-shadows --native-spatial --native-holds --campaign-vat
```

### 后续诊断与资源接入

[游戏资源接入与性能验收](content_onboarding.md) 适用于所有后续资源。自动检查覆盖范围以该文档为准。2026-12-13 的 `.godot/content-m4-v3` 正向扫描通过，245 个资源文件、60 波、120 处敌人引用、13 种模型与播放器组合。反向样本仅检出注入的无效剪辑。9 条 UID 路径回退警告对应的 3 份磁盘记录一致。高级技能 UI 回归曾因塔入树瞬间自动施法、随机装备和过期的塔技能配置产生断言失败。已隔离测试存档、固定随机源、手动施法夹具暂停入树自动释放，按镜像继承被动技能的规则验证技能栏。默认与候选开关的 headless 固定步样本 `.godot/m4-advanced-6.out`、`.godot/m4-advanced-7.out` 均无错误并通过。不得凭脚本末尾成功标记放行。

以下均为固定步 headless 单样本，单位 ms。事件摘要均为 `46d4b34c280e5ed17506cfe16daa17d0cb1565cf11eea29536580e0be82608c3`。样本有波动，不能据此推算图形性能或单项净收益。

| .godot 日志 | 修改 | 施法 | 伤害 | Buff 申请 | 到期 | 控制回调 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| m4-control2.out | 原生停步模式分离动画接收器，合并无外部监听的控制回调 | 118.15 | 50.25 | 53.67 | 19.21 | 13.13 |
| m4-control3.out | 飘字预算预检、复用命中位置、跳过空 Buff 组 | 107.52 | 37.57 | 54.66 | 22.20 | 15.37 |

从 m4-game-02 开始，记录器只在测量起点清零历史计数，验证命中、范围查询、候选、到期、补位、击杀的逐帧增量和是否等于战斗总量。此前带工作量列的记录误写了累计数，禁止引用其单帧工作量峰值。帧间隔与分段微秒值独立记录。

开发版 `.godot/m4-game-02` 在上方命令上追加 `--batch-skill-pulses --batch-starfall`。606 tick、76 帧、54.318 s，P95 2266.073 ms、最大 2544.977 ms、平均物理步 7.974，人口在带内 93.42%，失败。119904 次伤害、525 次技能区域查询、12330 个候选、2564 次到期、2222 次补位、2214 次击杀均对账成功。最慢帧补位 512、伤害 86，峰值击杀 931。与 game-01 负载不同，不做等量加速比。

新增 `--cache-enemy-layout` 仅缓存标准 EnemyResource 的脚本字段名。子类走原反射，值及空值判断按原序读取。固定步 headless `.godot/m4-vat6.bin` 120 tick 与 vat5 同为 31204 次伤害、169 击杀、157 补位、640 到期。生成累计 271.1 ms，含实例化 37.6、字段 9.4、入树 82.5 ms，逻辑死亡 164.4 ms。技能累计 4626.6 ms，伤害 2407.0 ms。退出仍报 dummy renderer 空材质，不能作为通过样本。

上述落雷样本之后移除了三个服务对单调递增租约编号的永久历史表。复用槽位的控制代次、到期堆事件版本保持独立。后续需复验长局内存。

### HUD、生成与控制回归

`.godot/content-m4-v4` 对 v3 做模型清单比对，记录无变化。正向、故障注入均通过。素材接入流程仍需运行时验收。

120 tick 固定步诊断，均为 31204 次伤害、169 次击杀、157 次补位、640 次到期。计时取分段累计值除以 120，单位 ms。HUD 更新与绘制分开统计。测试同时包含退出时的 dummy renderer 错误，不代表 Forward+。

| .godot 记录 | 改动 | HUD 更新 | HUD 绘制 | 字段复制累计 | 注册累计 |
| --- | --- | ---: | ---: | ---: | ---: |
| m4-vat7 | 关闭布局缓存，拆分计时 | 4.00 | 未采集 | 78.5 | 134.4 |
| m4-vat8 | --cache-enemy-layout --sparse-hud，数字按需格式化 | 2.64 | 15.22 | 8.2 | 132.4 |
| m4-vat9 | 追加 --native-hud，批量提交敌人四层纹理和边缘 | 2.80 | 13.62 | 8.6 | 142.6 |
| m4-vat10 | 绘制数据复用、单个等级数字缓存 | 2.57 | 9.26 | 8.6 | 132.3 |

`tests/m4_hud_render_smoke.gd` 在 Forward+ 同一透明视口内比较 48 个真实单位，覆盖拖尾、不同血量、缩放、悬停和数字。960×540 RGBA8 中 5 个像素的 9 个通道相差 1 级。加入的视觉检查上限为每通道 1 级且变化通道占比不超过十万分之一，属诊断阈值。严格模式 `--strict-pixels` 仍失败。参考和候选图位于 `.godot/m4-hud-reference.png`、`.godot/m4-hud-native.png`。正式默认未启用原生血条。

`--pulse-defense` 和 `--skip-guaranteed-skill-evasion` 仅为诊断组合。`.godot/m4-vat11` 共 19493 次简化魔法结算，伤害累计 2312.3 ms，vat10 为 2232.4 ms。没有确认收益。新增 M4_PULSE_DEFENSE_OK 覆盖临时加盾回调、护甲壳、暴击、随机状态和事件序号。仍沿用普通暴击、免疫和事件分发路径。

### 正式关卡重测及光环

`.godot/m4-game-03` 在 game-02 基础上加 `--cache-enemy-layout --sparse-hud --native-hud`。RTX 3060 开发版，607 tick，76 帧共 68.983 秒，97.37% 帧落在人口区间，230414 次命中、95 次技能、2377 次到期、2161 次击杀、2144 次补位。帧时 P95 2323.417 ms、P99 / P99.9 / 最大 3363.880 ms，所有帧超过 50 ms，平均 7.987 步。控制台及引擎日志无错误。峰值 14238 次命中、7073 次绘制、40575 个节点，特效队列峰值 2207。最慢帧 8 步、381 补位、294 击杀，注册 1213.716 ms、逻辑死亡 1934.732 ms，内含重入工作，切勿相加。与 game-02 命中量差异显著。后续应拆开光环、生死回调、Buff、属性与注册成本验证。

此后将 BattleContext 光环宿主初始和移动位置改为 WorldPose，跟随真实位置会影响范围内单位集合，必须与当前坐标语义的脚本路径对照。清除租约时回收来源反向索引。`--shared-aura-source` 对 STACK 的同源弱引用只做一次存活检查，普通与共享来源同时消失按租约编号清理。M4_SHARED_AURA_OK 测试 128 目标。REFRESH 可能转移来源，仍逐租约检查。`--native-overlap` 原生处理已进入目标的高度筛选，可能进入的新目标逐个回到脚本处理。M4_OVERLAP_PREFIX_OK 覆盖权威位置高度和退出顺序。

同一 120 tick 的 `.godot/m4-vat12` 和 `.godot/m4-vat13` 的 M4_CAMPAIGN 报告逐字段一致，36813 次伤害、778 次到期、90 次击杀、100 次补位。后者增加原生重叠检查，区域重叠累计 2460.1 → 1724.4 ms，帧间隔累计 10370.3 → 9745.9 ms，最大帧 488.7 → 491.6 ms。均有退出时 dummy renderer 空材质错误。报告一致不等于完整逐事件一致。下一轮需要拆分进入、离开、属性重算和回调成本，继续推进批量伤害、控制、HUD、出生与死亡的原生状态管理。

`.godot/m4-vat14` 在 vat13 上拆分区域进入、离开、销毁、属性重算计时。120 tick 对照 `.godot/m4-vat15` 增加 `--capped-aura`。30078 次进入、12088 次离开、27531 次满层、6243 次属性重算和其余工作量计数相同。27530 次满层直接通知，保留免疫、失效和同步更新。进入累计 1165.63 → 936.90 ms，重叠 1802.15 → 1557.22 ms，属性重算 127.68 → 128.25 ms，伤害仍为 2784.46 ms。M4_CAPPED_AURA_OK 同时检查通知和租约计数。未做正式长测和逐事件回放，退出空材质问题仍在。

### 技能脉冲与资源复核

在 vat15 上增加 `--pulse-scratch`，仅在一次技能批处理内复用未暴露的上下文和结果。普通敌人有外部修正、免疫、临时盾、特殊命中特性或需要播放音效时走完整结算。继续逐次读取施法者属性、暴击和防御，破壳、死亡与规则事件保留独立结果。新增 M4_PULSE_SCRATCH_OK，比较逐目标路径的通知顺序、数值、防御、随机数状态和事件序号，包含回调修改来源倍率及保留上下文。c16 四组冒烟通过。

`.godot/m4-vat16` 的 120 tick 报告较 vat15 只新增 25503 次复用路径命中计数，36813 次伤害、778 次到期、90 次击杀、100 次补位不变。伤害累计 2784.46 → 2397.2 ms，帧间隔合计 8981.6 ms，最大 379.4 ms。区域重叠 1584.9 ms，HUD 绘制 1130.6 ms。退出仍有 11 条 dummy renderer 空材质错误，仅用于归因，未通过验收。配置保持实验开关。

资源验收增加序列化依赖路径大小写和内容指纹。v6 检出 storm_tower.tscn 引用闪电特效的大小写错误，修正为磁盘实际文件名 vfx_Electric_strike_running.tscn。静态报告不覆盖动态加载和 GPU 开销，详见[接入规范](content_onboarding.md)。

### 满层光环、恢复与真实帧

`--native-capped-aura` 在原生查询里连续处理已满的一层常驻友方增益。仅支持已验证、无进入伤害、无目标标签筛选、无附加表现的普通 Enemy，核对实际组、租约、持有者、代次、免疫和选中状态。仅有已知且本次无可见效果的内置订阅时才可省去通知。遇到外部订阅、持有特效或可能改变状态的成员即停在其前，返回脚本，保持进入顺序。保留命中特性版本与缓存失效。c22 的 M4_NATIVE_CAPPED_OK 和 VAT 场景通过。早期 c21 夹具提前引用 ActionBar 导致自动加载失败、退出崩溃，已改为主场景加载后解析脚本。

120 tick 的 vat21 相比 vat16 新增 21308 次原生满层进入，其余报告字段相同，重叠累计 1584.95 → 1182.28 ms，帧间隔合计 8981.65 → 8433.98 ms。vat23 增加 `--range-effects`，按槽位和代次在恢复生命或魔法时暂停原生提交，回调后校验运动版本。c23 的 M4_RANGE_EFFECTS_OK、动画、重入、空间与存储测试通过。峰值原生范围行数 708 → 782，模拟累计 1039.62 → 1076.06 ms，暂无净收益，保持关闭。声音节流按实际时间工作，快速命中计数相差 3，战斗总量一致。以上 headless 数据均不能替代图形验收。

| RTX 3060 开发图形短测 | tick / 帧 | 秒 | P95 ms | 最大 ms | 命中 | 击杀 / 补位 |
| --- | --- | --- | --- | --- | --- | --- |
| m4-game-04 | 600 / 76 | 58.115 | 2480.280 | 3388.870 | 165626 | 2108 / 2084 |
| m4-game-05 | 602 / 76 | 79.995 | 3147.396 | 4004.713 | 428644 | 1883 / 1865 |

game-04 增加了区域优化与技能上下文复用，报告物品缺脚本。修正检查逻辑，认可有实现的药剂、升级道具、保底暴击和元素亲和配置，保留无效果资源错误并增加标识。c20 通过真实塔场景的成长、治疗和消耗回归，夹具隔离玩家技能 UI。game-05 增加原生满层光环，运行时无错误，105823 次原生进入，最慢帧命中 27951 次。伤害平均每 tick 56.67 ms，区域重叠 15.22 ms，模拟 13.67 ms。短测工作量不同，不可按帧时直接判定优化效果。新的 inclusive_segments 报告每段累计、每帧均值、按总物理步摊销、帧 P95 和最大值。嵌套计时不能相加。

### 独立包

先运行 `native/flight_step/build.ps1`，再运行 `python tests/export_m4_windows.py --output .godot/m4-pack-03`，输出目录须为新目录。使用 4.7.2 标准版 Windows Desktop 模板。仅复制 game 目录即可运行，保留 native-flight 子目录。manifest.json 保存引擎版本与文件哈希。用 `python tests/run_m4_campaign.py --output .godot/m4-release-01 --release-console .godot/m4-pack-03/game/TD-Demo.console.exe -- 候选开关` 重测，长测在分隔符前加 `--soak`。开关以各次 summary.json 的 command 数组为准。检查 native_classes 和原生移动行数，防止仅脚本运行。旧版 pack-02 曾无法发现 .tres.remap，改为按逻辑资源名加载。pack-03 不再导出引用已删除指示器的 Test/indicator/MousePointer.tscn，插件动态属性列表类型适配 Godot 4.7。构建器退出仍有 RID 和资源泄漏提示，未放行。

### 首轮 Windows x64 Release 基线

`.godot/m4-release-01` 使用 pack-03，Godot 4.7.2.stable.official.ed1daf0bf，RTX 3060，1920×1080 Forward+ 高画质，60 Hz 物理。五个原生类均已注册，原生移动峰值 749 行，打包 DLL 哈希为 1feb37b90deb275d2ba5dc278d57f550920ccc4085a327cfa70209e229c79156。运行日志无报错。600 tick 共 76 帧，51.102 秒，96.05% 帧在 950～1050 人区间。118 次技能、203712 次伤害、2527 次到期、2118 次击杀、2096 次补位。P95 1771.863 ms，P99、P99.9 和最大均 2178.481 ms，75 帧超过 50 ms，平均 7.895 步，时钟漂移，全部时限失败。

伤害每 tick 摊销 24.49 ms，光环重叠 18.63 ms，敌人模拟 11.52 ms。最慢帧 8 步、6 次命中、512 次补位，生成 1446.58 ms，注册 1105.38 ms，光环重叠 1398.86 ms。游戏与导出日志分别保留，后续打包脚本即使进程正常退出也将错误写入清单，并以非零状态结束。旧包清单未记录此字段。

### 光环与技能作用范围对照

以下为开发版 headless 固定 60 Hz 物理步、开启诊断的工作量对照。帧间隔为实际墙钟时间，不代表 Release 性能。保留原始输出和二进制记录 `.godot/m4-vatNN.out` 与 `.godot/m4-vatNN.bin`。

- 120 tick 的 vat21 → vat24 → vat25，原生光环查询支持新生成且尚未绑定姿态槽的单位，再增加单层已满组的目标索引。原生处理条目从 21308 增至 25419，重叠累计约 1182 → 1099 → 1026 ms。失效、免疫、外部观察者和租约释放由 M4_NATIVE_CAPPED_OK 覆盖。`--range-effects` 单独试验未见收益，保持关闭。
- 600 tick 的 vat26 → vat28，`--range-pulse` 增加 `--pulse-affixes`。保留精英倍率、诅咒、抗性及暴击的结算顺序，Boss、特殊命中特性、回调及可播放的接触音效走通用路径。命中复用 47148 → 148816，伤害累计 20260.84 → 17730.92 ms，帧间隔总和 65711.85 → 62979.35 ms。
- vat29 延迟分配事件元数据。伤害累计 17462.8 ms，帧间隔总和 63669.3 ms，尚无整场提速证据。与 vat28 均为 204589 次命中、2097 次击杀、2075 次补位、64050 次规则事件、2988 次到期。墙钟音效节流会改变复用次数。M4_QUEUED_PULSE_OK 覆盖排队后再施法，检查目标、来源、事件号、伤害上下文、结果和标签层数的独立性。
- 上述 headless 运行结束后仍有 dummy 渲染器空材质错误。旧版死亡段会重复累计嵌套击杀，自 vat30 起只累计最外层，并在 `--m4-diagnostics` 输出 M4_DEATH_US。local 包含 presentation 和 loot，各段还可能包含连锁伤害。
- pack-04 的编辑器退出仍报告资源未释放。打包和游戏两个进程分别检查，任何一个报错均不能作为正式放行依据。

### 连锁死亡与内容检查

vat30 整段 62657.1 ms，死亡外层累计 3290.1 ms，最慢帧 1231.9 ms，10317 次有效命中。另一个 1084.3 ms 的帧有 577 次击杀和 64 次补位，死亡路径占 904.1 ms。vat31 继续拆分，局部死亡信号累计 3253.1 ms，Buff 持有者死亡触发 2757.1 ms，Buff 清理 177.8 ms，战斗注销 102.6 ms。此处的触发时间包含嵌套伤害和连锁死亡，不可归因于 Buff 存储本身。

vat32 的 `--skip-resolved-bursts` 在 7895 个范围候选中避开了 986 次已死亡或已排队删除的普通敌人结算，保留追踪和附带 Buff 等可观察调用。死亡触发累计 2622.6 ms。关键计数和 vat31 一致，仍有严重超时。c32 M4_BURST_REENTRY_OK 验证同步回调杀死下一目标，开启追踪仍收到三次记录。c36 EXPANDED_COMBAT_CONTENT_OK 使用隔离存档，覆盖传染、毒爆及当前 51 个祝福、15 个传奇配方的注册数量，按实际内容检查 12 座塔的技能归属。

资源清单 v11 对照 v10 报告范围伤害和敌人脚本两项变动，拒绝通过。v12 加入间接运行代码及原生构建输入，正例记录 631 个运行输入，共 1826 个文件指纹，无警告。版本号仅用于定位本机候选清单，不代表已批准的发布基线。

### 第二轮 Windows x64 Release 诊断

`.godot/m4-release-02` 使用 pack-05，增加 `--range-pulse --pulse-affixes --skip-resolved-bursts --direct-movement-control`。DLL 为 3235348ebad7a72fc76d3f964c117a29f7c7bd684e8ca5eb42c278d0f4f83d83。RTX 3060、1080p Forward+ 高画质，601 tick、76 帧、42.064 秒。97.37% 的帧处于 950～1050 活敌区间，113 次技能、182570 次有效命中、2858 次到期、2132 次击杀、2117 次补位。P95 1322.000 ms，P99、P99.9、最大均 1929.738 ms，全部 76 帧超过 50 ms，平均 7.908 步，时钟漂移。两包工作量不同，不能据此推断单项收益。

按 tick 摊销，伤害 20.62 ms、模拟 11.15 ms、光环 9.31 ms、补位 4.33 ms。最慢帧 8 步，3733 次命中、670 次击杀、384 次补位，伤害 995.85 ms，嵌套死亡 894.78 ms，补位 491.13 ms。游戏日志无错误。导出日志含 226 个资源未释放，清单 clean_export 为 false。已单独复核文件哈希一致，仍禁止发布。此轮之后的 run_m4_campaign.py 在采集结束后读取 game 同级 manifest.json，并核对清单和实际文件集，缺失、变动或不干净的导出均判失败。

M3 headless 固定步 control4 → control5 → control6 诊断中，控制回调峰值 13.12 → 11.01 → 10.19 ms，集中到期 19.20 → 16.74 → 15.44 ms。最后一轮施法 88.50 ms、伤害 33.02 ms、Buff 申请 42.58 ms，仍失败。三轮事件状态摘要相同。之后为避免独立加载时依赖自动加载项，将普通敌人类型确认移至战斗调用方。c38 的移动、存储、队列、连锁、VAT 和扩展战斗冒烟均无脚本错误。

### 原生到期调度对照

`--native-buff-timeline` 配合启用原生扩展的配置，启用 TDBuffTimeline。每个有到期时间的租约对应一个可改期和取消的索引，周期项按代次核对。到期时间比较、同租约周期与到期的先后、同时间按租约编号排序沿用脚本逻辑。原生只持有时间、编号、代次和类别。遇到周期事件返回脚本，执行后重新取堆顶。已有计时器在扩展可用后的下一次插入时迁移。

- c41 的 M4_TIMELINE_PARITY_OK 比较纯脚本、原生、先脚本后迁移三种路径。256 个带周期的 Buff，包含提前、延期、取消、到期优先、回调新增和清空，881 条记录完全一致。COMBAT_BOUNDARY_OK 同时通过。音频回收用墙钟超时，固定步测试的 quit-after 1500 可能提前退出，必须核对结束标记与完整日志。
- vat39 仅注册类，计时器一直留在脚本队列，不能用于证明已启用原生。vat40 实际启用，采样开始时已有 1090 个计时器，验收同时检查 native_classes 与 native_timeline。600 tick 的 Buff 总段 663.84 → 624.61 ms，到期处理 294.67 → 289.75 ms。帧间隔总和 62375.87 → 63396.17 ms。有效命中、击杀、补位、规则、到期计数相同，不能据此认定整体提速。
- control7 事件状态摘要与 control4 相同，施法 90.22 ms、伤害 33.32 ms、Buff 申请 42.72 ms、集中到期 16.53 ms、控制回调 10.74 ms。原生调度未解决逐单位回调成本，仍在实验开关后。pack-05 早于本次原生变更。

### 密集范围效果刷新

`--batch-impacts` 让陨石类范围命中共享一次来源准备，逐目标检查现有租约。在同来源、同有效定义、相同组和最强效果策略下，仅更新期限和通知。vat40 → vat42 的 600 tick 固定步样本，44416 个目标中 42580 次刷新原租约。技能累计 26121.84 → 24906.84 ms，帧间隔累计 63396.17 → 61428.42 ms。有效命中、击杀、补位、规则事件和到期总数一致。c43 M4_IMPACT_REFRESH_OK 逐目标与批处理对照验证回调改变下一目标减速免疫，检查剩余时长、速度和清队。c42 先前将减速免疫误设为魔免导致断言失败，已修正夹具。

### 物理溅射与法力盾

- vat43 只放行法力耗尽的护盾，259 次命中。vat44 的 `--shield-pulse` 增加 85 次有法力的护盾，检查防御前后两种扣除顺序，伤害累计 17237.49 ms，未见收益，后续实测默认不带此开关。
- vat45 在 vat42 配置上增加 `--splash-scratch`。普通投射物的二次物理伤害使用已结算的来源倍率，沿用单体护甲公式。暴击、负甲、护盾、破壳、必闪、免疫、回调保留上下文与中途改穿透都在 c46 检查。命中回调、可能闪避和暴露结果等情况会放弃复用。24551 次走快捷路径，伤害累计 16981.85 → 15341.25 ms，帧间隔累计 61428.42 → 57643.99 ms，关键计数相同。单次固定步对照不能代表 Release。含 11 条 UID 回退警告，磁盘 UID 核验通过。
- 资源候选 v13 包含 632 个运行输入和 1827 个文件哈希。相对 v12，8 项变更，新增原生调度头文件。正例和故障注入通过，各有 9 条 UID 回退警告，磁盘核验无不符。

- pack-06 / release-03 使用 vat45 开关，确认原生调度启用。600 tick 用时 41.767 s，共 76 帧，189124 次有效命中，2085 次击杀，2087 次补位。P95 1156.40 ms，P99、P99.9 与最大值均为 2609.354 ms，75 帧超过 50 ms，平均 7.895 步。最慢帧含 982 次击杀、384 次补位，伤害 1616.35 ms 内含死亡链 1526.20 ms，生成 450.62 ms。未通过帧时间、物理步、时钟和导出清洁度检查。

### 原版关卡时序与模型扩展

- `.godot/m4-orig-pair01` 记录了控制存储提前注册死亡回调带来的偏差。第一关第 4 波生命伤害 16836.4133 → 16900.2669，事件 139 提前 10 tick。分别测试移动、伤害、计时、控制开关后，仅开启 timed-control-store 可复现。恢复首次 Buff 申请时注册，保留预注册控制槽。
- `.godot/m4-orig-pair02` 使用 vat45 加 merge-vat-surfaces，在开发环境固定 60 步、种子 42、balanced 策略下对比原版两关。第一关 17 波 987 条事件，第二关 4 波 53 条事件，均战败。两边所有样本字段与摘要相同，无引擎错误。未覆盖通关、奖励及最终默认配置。
- c47 的模型测试脚本预加载依赖自动加载单例导致测试进程崩溃，改为启动后加载。c48 合并狼 4574 顶点 5886 索引，恶魔 4337 顶点 14352 索引。vat48 与 vat49 正式场景 8 种群体模型均可预烘焙，回退 0。各 204589 命中、2097 击杀、2075 补位、64050 规则事件、2988 到期。与回归并行，只比较计数。范围爆炸含嵌套处理分别占顶层死亡触发约 3025 和 2870 ms。两次均有 dummy 渲染器退出错误。
- vat49 新增 range-effects 与 regen-ranges，原生范围行数 244205 → 389424，总行数 590899。随后补充满血停止恢复、低于 HUD 通知阈值的数值变化唤醒、compact-damage-tags 直接提取击杀数据。c50 暴露独立 Store 脚本的单例加载依赖，改用脚本路径校验。c51 存储、动画、雷击与 VAT 四项通过且无断言或引擎错误。

- pack-07 / release-04。600 tick 共 76 帧、41.090 s，P95 1157.434 ms，P99、P99.9 与最大均 2685.105 ms，平均物理步 7.895。模拟均值每步 11.43 → 9.07 ms，伤害 20.30 ms，区域重叠 8.78 ms，补位 4.23 ms。最慢帧死亡链 1580.04 ms、补位 460.24 ms。相对 release-03 有效命中少 2 次（189122），击杀、补位、到期及规则事件一致，原因待查。导出仍有 226 个残留资源。vat51 固定步复测 204589 命中，关键计数与 vat48 相同。
- TDCombatVitals 候选使用每场独立的双精度生命列，代次校验，退场把生命值还给原脚本接口。c52 测试重复目标、致死前停止、无效代次和跨存储迁移。c53 测试无暴击技能脉冲的静默前缀，中途回调能看到之前的伤害并改变后续来源倍率。只在 `--native-vitals` 启用，单项通过不表示战斗已达到帧预算。

### 候选取舍与交付检查

- vat53 未命中原生批量生命值入口。vat54 对可能暴击的来源按目标记录随机状态，批次在暴击、致死或监听者之前截止。c54 对照了 0 与 25% 法术暴击率下的脚本和批量结果、事件序号、重复目标和随机状态。正式关卡中 1000/1000 行有效，10075 次命中走原生批次，最大批次 29。相对 vat51，命中、击杀、规则事件及到期数相同，伤害累计 16151.07 → 17461.67 ms。该实现的脚本预检成本偏高，暂不加入正式候选。
- control8 / control9 固定步单次落雷，事件摘要均为 46d4b34c280e5ed17506cfe16daa17d0cb1565cf11eea29536580e0be82608c3。后者开启 `--inline-move-lease`，首个移动锁存入注册行，后续来源仍使用共享计数和独立代次。c55 检查重叠锁和旧句柄。施法 95.83 → 92.59 ms，伤害 35.03 → 33.92 ms，Buff 48.06 → 46.20 ms，到期 15.30 → 16.04 ms，回调 9.77 → 10.36 ms。未通过，保持关闭。
- pack-08 塔预览静态函数错误，连带 orig-pair03 第二关无效。修复后 orig-pair04 两关各自与原配置逐事件一致，摘要同 pair02。两关均为战败结束，仍须完整通关验证。
- 导出阶段把脚本循环预加载的资源改为节点持有，pack-09 导出进程剩余资源 197。pack-10 曾误排除 asset_lab，已废弃。pack-11 仅在原有无效指示器排除项之外排除 docs，已查打包日志有树木场景和 remap，PCK 1880675228 字节。导出退出时仍有 184 个残留资源和 RID 错误，不可发布。
- v14 旧清单遗漏跳转场景。v16 加入 Main、Levels、Player、Components 和 ResourceManager.COMBAT_PATHS，记录递归依赖 1031 条、运行输入 648 项、2392 个指纹。Windows 排除项与运行依赖交集为空。正例和无效动画注入均通过，0 警告。资源审核仍需实机证据。

- `m4-orig-pair05` 使用两关共有的六种塔，避免早期 balanced 策略在第二关等待不可用塔。两关各建 32 塔，均在第 13 波失败，参考与候选的 665 / 750 条事件摘要一致，未覆盖胜利。
- `m4-release-05` 使用包 11，预热 629 步，601 步耗时 45.671 秒，共 76 帧，P95 1529.451 ms，P99、P99.9 和最大值 1928.682 ms，75 帧超过 50 ms，平均物理步 7.908，人口命中率 94.74%。233847 次伤害、2095 击杀、2093 补位。平均每步伤害 23.75 ms、模拟 12.94 ms、区域重叠 8.97 ms、生成 4.11 ms。预热步及战斗量不同，不能直接和 03、04 比速度。游戏日志无错，导出清理报错仍阻断验收。
- `m4-vat56` 开发固定步对比 51，204589 次命中、2097 击杀、2075 补位、64050 规则事件和 2988 到期一致。纯伤害捷径 6338 次，总伤害耗时 16151 → 16525 ms，无净收益，保持关闭。
- 使用 content-m4-v16 对包 10、11 实际 PCK 目录回查，共 1491 项依赖及运行脚本，分别缺失 40 / 0 项。历史回查仅证明路径覆盖。后续导出生成同批清单并检查重映射目标，验收复核清单和包哈希。

- `m4-vat57` 仅改精英逐帧逻辑没增加连续提交，已撤回，精英仍用完整节点。58 以 `--preserve-ranges` 区分回复变化和位移变化，眩晕期间在两次扫描之间按新速度同步原生行。对比 51，590899 行中连续处理 389418 → 439632，停止状态回退 65070 → 17693，模拟 6245.57 → 5944.27 ms。受控变速、首步距离与行走测试通过。60 的施法上下文类型优化总耗时 57119.04 ms，高于 58 的 56148.75 ms，撤回。三组的命中、击杀、补位、规则和到期总数均与 51 一致，不能由此证明逐事件等价。固定步开发样本退出时仍有 dummy renderer 的材质错误。

- `m4-pack-12` 清单检查通过，无警告，6500 个包条目覆盖所有 1491 项，导出时仍有 184 个资源未释放。`m4-release-06` 预热 632 步，实测 600 步共 76 帧，41.976 秒，人口命中率 97.37%，P95 1369.445 ms，P99、P99.9、最大值 2096.746 ms，平均步数 7.895。202398 命中、2108 击杀、2084 补位。最慢帧累计 18613 命中，1194.45 ms 伤害，276.35 ms 规则。游戏日志无报错，未达标。
- `--m4-tick-trace` 在每步结束额外记录分段和计数，保存到帧记录旁的 .ticks 文件，使用 `m4_trace.analyze_steps` 按帧验证归属。该诊断不替代帧时间。开发无图形 `m4-vat61` 的 600 步中，关卡、伤害、模拟、区域重叠各自超过 16.67 ms 的步数为 258、128、73、62。第 920 步命中 10317 次，关卡段 1120.865 ms。第 928 步击杀 559 个，死亡处理 804.853 ms。六项物理步计数与帧汇总差均为 0。

- 61 至 64 的逐步摘要 `79c51e5dad073d9853f649fe30990c51ca92d0f4eb4936dd28ab820634a0fc37` 一致，包含物理帧号、活敌数和六类工作量，不含全部事件或姿态。运行 `python tests/m4_trace.py .godot/m4-vat64.bin` 可自动合并 .ticks。62 使用 native-bursts，处理 7890 个候选，死亡段耗时从 3185.8 增至 3754.0 ms，保持关闭。此轮原生 DLL SHA256 为 `2688696C019C0CD9A75A904FACAB504459D87F1C22A2C20519B675A16C9FE3FB`。
- 63 起诊断模式对连锁死亡逐层扣除子死亡占时。63 查询及筛选约 22 ms，掉落 416.731 ms。64 的 `--indexed-loot` 仅在塔的子集中按场景顺序查询，仍检查 selectable_units 资格，掉落降至 154.387 ms。死亡累计 3334.504 → 3033.144 ms。清理、注销、表现及爆炸仍开销显著。无图形交互测试出现视口错误并暴露旧资源动画缺失。修正后使用 Forward+ 运行 `verify_four_fixes_smoke.gd`，c65 共 45 项通过，包含移出再加入可选组和边界位置。

- 资源审计 18 包含全部 45 个独立敌人定义，290 个文件、60 波、165 处引用、36 个模型与播放器组合、1106 项依赖、2474 份哈希。正向及注入缺失剪辑用例均通过。8 个旧定义将 null 动画显式改为空，另 6 个按已绑定模型修正行走名称。模型及战斗属性未替换。
- 隔离导出初次遗漏 data.hterrain。显式包含后，13 和常规 14 目录均为 6500 项，仅 UID 缓存不同。13 缺地形 UID，启动时回退路径。14 导出器退出仍有 184 项资源残留。15 使用 `--recovery-mode` 和经审计的地形 UID 补全，导出无错误。14 和 15 的 2687 组 UID 映射相同，目录载荷摘要仅 UID 缓存顺序和新增校验的 m4_resource_audit.gdc 不同，游戏脚本及 DLL 一致。修复适用于隔离构建，常规编辑器残留尚未消除。

- `m4-release-07` 第 15 包，导出及运行未报错，无无效 UID 回退。预热 629 步，实测 601 步 76 帧，44.111 秒，人口命中率 94.74%，P95 1141.729 ms，P99、P99.9 及最大值 2129.336 ms，平均物理步 7.908。242296 命中、2095 击杀、2093 补位、3086 到期。单步峰值包括第 920 步 10361 命中、伤害 775.232 ms，第 964 步 397 击杀、死亡 439.240 ms，第 1136 步生成 98.511 ms、区域重叠 80.951 ms。六类工作量逐帧和逐步汇总一致。

- 67 增加可选 `--native-magic` 属性列。普通技能在 C++ 按原乘法顺序计算易伤、元素、精英和诅咒加成、抗性、穿透及伤害上限，法力护盾沿用原路径。测试覆盖 36 个数值组合、复用槽位代际和实际原生命中。扩展 SHA256 为 `7E0A07030681133FD30E150E3C0F54157593909AD7A85A1604E07675717FD796`。148810 次原生命中，和 64 的 600 个物理步工作摘要一致。伤害段 16693.2 → 16611.9 ms，尚无明确收益，保持关闭。
- 千单位双时钟矩阵命令为 `python tests/run_pressure.py scale-ladder --m3-ab joint --m4-candidate --frame-trace --output .godot/m4-joint-02`。每个场景每个时钟分别 AB、BA、AB 各跑一对。落雷另跑两个四轮样本。A 是原先 joint 的参照，B 在原 joint 上增加 30 塔场景的原生空间索引、阴影、增量路径、保持受控姿态、计时堆、直接控制、稀疏和原生 HUD、受控变速、回复、掉落索引、属性布局和 VAT 合并。实验性的 native-magic、native-vitals、native-bursts 未加入 B。

### M3 全矩阵复测（候选 64，.godot/m4-joint-02）

38 个 600 tick 样本。下列每组给出三对交错中的候选 P95，单位为 ms。

| 场景 | 自由时钟 | 单步 |
| --- | --- | --- |
| 移动 | 14.934 / 15.061 / 15.037 | 13.738 / 13.871 / 13.806 |
| 30 塔 | 17.459 / 17.050 / 16.873 | 15.444 / 15.709 / 15.539 |
| 全屏单次 | 48.420 / 41.312 / 42.240 | 51.734 / 52.501 / 53.471 |

移动单步未复现 21.81 ms，六次移动最慢帧均在 60 帧边界。30 塔各 540 次开火，自由时钟三次均超预算。单次落雷伤害 280000，命中及到期各 1000。原比较器将候选新增的 damage_batch_flushes 诊断项也算入玩法差异，原报告保留。修正比较器后另存 workload-review.json，18 对均无玩法计数或事件摘要差异，耗时超限仍失败。

四轮自由 / 单步 P95 为 54.514 / 61.173，施法峰值 104.247 / 114.244，伤害 37.810 / 40.913，Buff 申请 51.513 / 57.214，到期 18.008 / 17.276，控制回调 11.597 / 11.169。采样结束队列 1420 / 0，随后均播放 4000 道且余量为零。

### 索敌与分档专项

使用 `python tests/run_pressure.py scale-ladder --m4-ab first --frame-trace --scale-clock free --output .godot/m4-first-01`。三对玩法记录可比。FIRST 只裁剪有有效移动绑定的普通敌人，等距全部保留，未绑定行参与脚本裁决。最前排不可攻击且其他目标不足以排除后续行时，重查完整候选。分档保留 96 个近景名额，分界同分时沿用原排序。

- 01 的 A / B 整帧 P95 分别为 16.986、17.269、16.863 / 16.636、16.679、16.941 ms。索敌 P95 为 1.234、1.242、1.162 / 0.509、0.543、0.497 ms。每次 17 个分档样本，选择阶段中位耗时 2.763–2.852 → 0.141–0.158 ms。两组候选超线。
- 将上面命令的 first 换为 cache，输出为 .godot/m4-cache-01。A 已含前一项优化。B 启用原生距离采样和三角形索引重排，每次 15368 个距离样本。三对 GPU P95 为 13.88、13.18、13.17 → 13.31、13.00、12.84 ms。整帧 P95 为 17.625、16.788、16.550 → 17.015、16.710、16.685 ms。未证明足够的整帧改善，保持可选。c70 断言覆盖狼和恶魔合并前后的有向三角形集合及重数、姿态距离、恢复绑定、分档同分和切换。

### 全屏有序结算与控制到期分析

在 .godot/m4-strikes 中以 02 单步全屏第一对 B 的命令为基准，额外开启 `--cohort-stuns --packed-vat-tiers --vat-tier-diagnostics --profile-strike`。每项 600 tick。单位 ms。逐段诊断有额外成本，均为单次探索，尚未通过交错复验。71 缺少 VAT 计时，判无效。

| 样本与累积改动 | 施法 | 伤害 | Buff | 到期 | 控制回调 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 72 普通移动锁共用来源、通知检查 | 95.107 | 39.355 | 42.710 | 17.280 | 10.617 |
| 73 再加 `--split-vitals` | 94.666 | 35.876 | 44.674 | 19.081 | 11.808 |
| 74 再加 `--quiet-strikes` | 73.336 | 15.465 | 44.059 | 17.894 | 11.013 |
| 77 再加 `--native-stun-resume` | 69.748 | 14.512 | 42.569 | 8.832 | 7.926 |
| 78 原生属性名及数组访问调整 | 72.123 | 15.023 | 43.540 | 8.954 | 8.057 |

上述有效样本各 1000 命中、1000 到期、1000 道播放、98 批伤害通知，玩法比较与基准相符。74 直扣 895 次。77 将已出堆的纯移动锁按顺序在首个外部观察者、代次错误或多来源锁之前提交，批内清理也计入 control_callbacks。c77 测试在到期前动态接入监听时走脚本，第二轮原生解除 3 个移动锁，额外持锁的单位保持停止直至最后来源释放。78 的改动未显示独立收益。新路径尚未在原版战役和完整压力环境验证。

### 近景控制与落雷显示

80 保留 96 个近景 Actor 的完整动画，对无监听、仅骨骼轨道的动画控制器开放同步快速提交。81 再加原生时间表写入。批次遇到重复目标、外部回调或特殊状态必须先提交前缀。c89 三组回归包含近远景切换、重入与多来源控制。以下为单步 600 tick 探索，时间单位 ms。

| 样本 | 施法 | 伤害 | Buff | 到期 | 控制回调 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 80 | 68.051 | 11.588 | 42.361 | — | — |
| 81 | 51.655 | 9.822 | 29.289 | 7.349 | 6.422 |
| 89 | 53.742 | 9.985 | 30.283 | 8.100 | 7.074 |

85 至 86 监控灯光租约并关闭已冷却的通道更新，灯光扫描从 39362 次降到 201 次，帧 P95 从 57.079 降到 52.59。87 共享冲击发射器，P95 为 43.52。88 再合并命中火花，P95 为 38.285，绘制调用 P95 为 1790。89 合并六种闪电和地面灼痕网格，P95 为 36.989，绘制调用 P95 为 1555。88 和 89 均为 3000 组、66000 粒子、1000 次命中、1000 次到期，两批伤害通知。GPU P95 从 15.469 波动至 34.615，不能据此认定 GPU 收益。独立 Forward+ 测试 strike_stream_smoke.gd 在 640×360 观察两侧发光、清空、复用和提前回收压缩。实际验收保持 1080p。

开发版正式关卡 82 与 64 的工作量摘要相同，600 tick 内 204589 命中、2097 击杀、2075 补位、64050 规则事件、2988 到期。伤害累计从 16693 降至 15954.5，单步 10317 命中仍耗时约 1075。无图形模式退出有 11 条材质错误，不能作为无错误验收。83、84 的脚本脉冲窗口未显示净收益，已撤回。

### 队列、光环和战斗分段

- trial90 在 89 基础上关闭分段剖析，单步每 120 tick 连放。600 步帧 P95 41.966、P99 50.292 ms，平均物理步 0.9983。4000 道入队、启动、回收，峰值每帧 12 道，首轮启动尾延迟 83 帧，第 600 tick 积压 0，12000 组共 264000 个共享粒子。施法 53.915，伤害 11.406，Buff 30.201，到期 9.002，控制 7.785 ms。此数据只证明单步队列完整。
- trial91 单轮加入 `--packed-holds`，903 行直写，保留完整的近景动画。施法 50.479，伤害 10.311，Buff 26.881，到期 7.888，控制 6.983 ms。trial96 再加 `--packed-strike-cues`，施法 48.640，伤害 10.023，Buff 27.040，到期 8.527，控制 7.595 ms。均通过工作量对照，均未达预算。
- vat92 开启 `--fused-aura`，754 次重叠结果未变。首次进入前按同一姿态判断平面和高度，进入后只缓存平面查询，逐行读取最新高度。c92 覆盖更改高度、退出和未变成员。与 vat82 对比 341089 次进入、51380 次退出、48888 次属性重算相同，光环累计 5862 → 5396 ms。最慢 93.9 ms，其中进入 91.3 ms。
- vat93 增加 `--profile-pulse`，伤害分段含嵌套击杀。vat94 合并 64131 次内部 HUD 更新无净收益，已撤回该项。vat95 保留 `--typed-pulse` 并增加 `--cooling-rules`，只对全部处于冷却且条件纯净的全局伤害规则省去载荷，保留事件序号。事件实际派发 18837 次，省去 45213 次。c95 包含改变规则条件、按目标冷却、两个规则、冷却结束。派发分段从 3423 降至 2480 ms。
- vat97 原生法术计算 148836 次，伤害累计 15996 ms，未优于 vat95 的 15796 ms。c97 覆盖负抗性、穿透、伤害上限、失效代次、64 组暴击与 RNG。vat98 改用 `--native-vitals --spell-prefix`，只处理连续的普通非致死命中，遇到观察者、致死、护盾、文字或音频需要即停。覆盖 11619 次，最长 99，伤害累计 16008 ms。c98 重复目标和回调边界通过。上述 600 步工作量摘要相同，不能证明所有状态相同。
- `--m4-state-proof` 在每步生成独立 SHA-256，记录事件序号、两套战斗随机状态、累计击杀与补位、Buff 租约数、按管理器顺序的生命上限与当前生命、魔法、壳盾、状态、控制掩码和三维位置。只用于固定步正确性对照，禁止用于十分钟验收。用 `tests/m4_trace.py` 的 `compare_state_proofs` 比较两个 .bin.proof 文件，返回首个差异样本序号或空值。

当前未通过实际游戏十分钟测试、M3 全矩阵及默认切换。测量中的各段可能嵌套，不能求和当作总耗时。
