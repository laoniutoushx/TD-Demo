# 01. 核心玩法循环与全屏上限胜负机制（复用现有战斗架构）

> 本设计严格复用 Godot 工程现有 `DamageSystem` / `DamageResolver` / `UnitRuntime` / `BuffService` 机制，不新增底层引擎尚未支持的攻击类型，仅在此基础上扩展**全屏人口上限胜负**与**可调伤害/护甲公式**。

---

## 1. 核心玩法定位与世界观
- **核心主题**：**东方神祇对抗西方兽人军团与西方神明，守护世界树**。玩家构筑东方防线，借助中国古代神明（祝融、雷震子、共工、后土、赵公明）的机制祝福，抵御不断涌入的西方兽人大军与降临的西方神明 BOSS。
- **循环圈 + 全屏人口上限制**：怪物沿世界树外围环形路径持续行进，以**全屏同时存活怪物总人口**控制胜负（防止兽人大军围困世界树）。
- **复用现有单位与事件流**：
  - 复用 `TurretResource` 的索敌模式（`FIRST` 优先最靠前 / `NEAREST` 最近）与 `on_primary_hit_buff`、`bounce_times`（弹跳链）、多火力点并发。
  - 复用 `CombatContext` 事件总线：`on_attack_fired`、`on_primary_hit`、`on_shell_broken`（破壳触发）、`on_unit_killed`。

---

## 2. 全屏上限胜负判定（Population Cap）

| 参数名（`game_rules.json`） | 默认值 | 说明 |
|---|---:|---|
| `max_population` | `50` | 全屏允许同时存在的最大怪物人口数 |
| `grace_seconds` | `5.0` | 达到或超过上限后的宽限时间（设为 `0` 则超限瞬间判负） |
| `total_waves` | `20` | 通关总波次数 |

- **人口权重**：普通怪 `1`、精英怪 `2`、BOSS `5~8`。
- **胜利**：通关全部 `20` 波且击杀最终 BOSS。
- **失败**：`current_population >= max_population` 持续超过 `grace_seconds`，或 BOSS 狂暴倒计时结束未击杀导致召唤怪撑爆上限。

---

## 3. 伤害与分层防御结算（复用 `DamageResolver` + 攻防类型矩阵）

完全对齐 `System/damage_system/damage_resolver.gd` 的分层防御流程，并在 `raw_dmg` 阶段引入**普通 + 五行（金木水火土）+ 神圣/英雄** 7×7 伤害类型矩阵：

1. **暴击、攻防类型倍率与输出乘区**：
   - `type_mult = DamageMatrix[tower.attack_type][target.armor_type]`
   - `raw_dmg = base_atk * damage_dealt_mult * type_mult * (crit_multiplier if crit else 1.0)`
   - 若目标闪避（`evasion_chance`）命中则本次伤害为 `0`（`MISS`）。

### 攻击类型 × 护甲类型伤害矩阵（`game_rules.json` 可调）

> 五行相克：**金克木、木克土、土克水、水克火、火克金**（克制 `1.35x`，被克 `0.75x`，其余 `1.00x`）。

| 攻击 \ 护甲 | 普通 (`normal`) | 金甲 (`metal`) | 木甲 (`wood`) | 水甲 (`water`) | 火甲 (`fire`) | 土甲 (`earth`) | 英雄 (`hero`) |
|---|---:|---:|---:|---:|---:|---:|---:|
| **普通 (`normal`)** | `1.00` | `0.90` | `0.90` | `0.90` | `0.90` | `0.90` | **`0.65`** |
| **金系 (`metal`)** | `1.00` | `1.00` | **`1.35`** | `1.00` | **`0.75`** | `1.00` | `0.75` |
| **木系 (`wood`)** | `1.00` | **`0.75`** | `1.00` | `1.00` | `1.00` | **`1.35`** | `0.75` |
| **水系 (`water`)** | `1.00` | `1.00` | `1.00` | `1.00` | **`1.35`** | **`0.75`** | `0.75` |
| **火系 (`fire`)** | `1.00` | **`1.35`** | `1.00` | **`0.75`** | `1.00` | `1.00` | `0.75` |
| **土系 (`earth`)** | `1.00` | `1.00` | **`0.75`** | **`1.35`** | `1.00` | `1.00` | `0.75` |
| **神圣 (`divine`)** | **`1.25`** | **`1.25`** | **`1.25`** | **`1.25`** | **`1.25`** | **`1.25`** | **`1.00`** |

2. **受击易伤乘区**（`damage_taken_mult`）：
   - `remaining = raw_dmg * damage_taken_mult`
3. **护甲 / 魔抗减免**：
   - **技能伤害（`SKILL`）**：`remaining *= (1.0 - clamp(magic_resistance, 0, 1))`
   - **普攻伤害（`UNIT`）**：
     - 现有工程默认（`flat`）：`remaining = max(0, remaining - armor_amount)`
     - 可选调优公式（`flat_with_floor`）：`remaining = max(remaining * 0.15, remaining - armor_amount)`（防止低攻速快塔对高甲怪完全 0 伤害）
4. **护壳层（`armor_shell_remaining`）**：
   - `shell_damage = min(armor_shell_remaining, remaining * shell_damage_multiplier)`
   - `remaining = max(0, remaining - shell_damage / shell_damage_multiplier)`
   - 护壳归零瞬间触发 **`on_shell_broken`** 事件（可联动祝福额外伤害/眩晕/回金）。
5. **护盾层（`temporary_shield` + `shield_remaining`）**：吸收剩余伤害。
6. **生命值（`health`）**：扣除生命，归零触发 **`on_unit_killed`**。
