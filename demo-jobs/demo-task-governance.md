# HyperPod Task Governance Demo — 多团队资源分配模拟

## 1. 集群环境

| 项目 | 值 |
|------|-----|
| HyperPod 集群 | `hp-cluster-hypd-ohio-0225` |
| 集群 ARN | `arn:aws:sagemaker:us-east-2:596899493901:cluster/i8rs9stwu895` |
| EKS 集群 | `eks-cluster-hypd-ohio-0225` (K8s 1.33) |
| Region | us-east-2 |
| Task Governance Addon | `amazon-sagemaker-hyperpod-taskgovernance` v1.3.1 (Kueue v0.12) |

### 计算节点

| 节点 | 实例类型 | GPU | 实例组 |
|------|----------|-----|--------|
| hyperpod-i-0c5ba043e55a7ac14 | ml.p4d.24xlarge | 8x A100 | p4d |
| hyperpod-i-063d91feaef31343d | ml.p4d.24xlarge | 8x A100 | p4d |
| hyperpod-i-0071414a2d13e6486 | ml.p4d.24xlarge | 8x A100 | p4d |
| hyperpod-i-0241404f4496f7f4e | ml.m5.4xlarge | - | management |

**总 GPU 资源：3 台 p4d = 24 GPU**

---

## 2. Governance Policy 配置

### 2.1 Cluster Policy（计算优先级）

通过 `ClusterSchedulerConfig` 定义任务优先级和调度策略：

```bash
aws sagemaker create-cluster-scheduler-config \
  --name "cluster-policy" \
  --cluster-arn "arn:aws:sagemaker:us-east-2:596899493901:cluster/i8rs9stwu895" \
  --scheduler-config '{
    "PriorityClasses": [
      {"Name": "inference",       "Weight": 100},
      {"Name": "experimentation", "Weight": 80},
      {"Name": "training",        "Weight": 70},
      {"Name": "fine-tuning",     "Weight": 60}
    ],
    "FairShare": "Enabled"
  }'
```

| 优先级类 | 权重 | 说明 |
|----------|------|------|
| inference-priority | 100 | 推理任务，最高优先级 |
| experimentation-priority | 80 | 实验探索任务 |
| training-priority | 70 | 模型训练任务 |
| fine-tuning-priority | 60 | 微调任务，最低优先级 |

Fair-share 启用后，借用资源时按 `FairShareWeight` 权重分配。

### 2.2 Compute Allocation（团队配额）

#### Training 团队 — 2 台 p4d（16 GPU）

```bash
aws sagemaker create-compute-quota \
  --name "training-policy" \
  --cluster-arn "arn:aws:sagemaker:us-east-2:596899493901:cluster/i8rs9stwu895" \
  --compute-quota-config '{
    "ComputeQuotaResources": [{"InstanceType": "ml.p4d.24xlarge", "Count": 2}],
    "ResourceSharingConfig": {
      "Strategy": "LendAndBorrow",
      "AbsoluteBorrowLimits": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}]
    },
    "PreemptTeamTasks": "LowerPriority"
  }' \
  --compute-quota-target '{"TeamName": "training", "FairShareWeight": 100}' \
  --activation-state Enabled
```

#### Inference 团队 — 1 台 p4d（8 GPU）

```bash
aws sagemaker create-compute-quota \
  --name "inference-policy" \
  --cluster-arn "arn:aws:sagemaker:us-east-2:596899493901:cluster/i8rs9stwu895" \
  --compute-quota-config '{
    "ComputeQuotaResources": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}],
    "ResourceSharingConfig": {
      "Strategy": "LendAndBorrow",
      "AbsoluteBorrowLimits": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}]
    },
    "PreemptTeamTasks": "LowerPriority"
  }' \
  --compute-quota-target '{"TeamName": "inference", "FairShareWeight": 100}' \
  --activation-state Enabled
```

#### 配额总览

| 团队 | nominal GPU | 可借用上限 | 共享策略 | 抢占策略 |
|------|-------------|-----------|----------|----------|
| Training | 16 (2 台 p4d) | 8 (1 台) | Lend & Borrow | LowerPriority |
| Inference | 8 (1 台 p4d) | 8 (1 台) | Lend & Borrow | LowerPriority |
| **总计** | **24 GPU** | | **Cohort: shared-pool** | |

### 2.3 创建后自动生成的 K8s 资源

Policy 创建后，SageMaker 自动在 EKS 集群中生成以下资源：

| K8s 资源 | 名称 | 说明 |
|----------|------|------|
| Namespace | `hyperpod-ns-training` | Training 团队的命名空间 |
| Namespace | `hyperpod-ns-inference` | Inference 团队的命名空间 |
| ClusterQueue | `hyperpod-ns-training-clusterqueue` | Training 的资源队列 |
| ClusterQueue | `hyperpod-ns-inference-clusterqueue` | Inference 的资源队列 |
| LocalQueue | `hyperpod-ns-training-localqueue` | Training 的本地队列 |
| LocalQueue | `hyperpod-ns-inference-localqueue` | Inference 的本地队列 |
| WorkloadPriorityClass | `inference-priority` (100) 等 4 个 | 优先级定义 |
| ResourceFlavor | `ml.p4d.24xlarge` | 实例类型标签映射 |
| Topology | `hyperpod` | 网络拓扑定义 |

---

## 3. 任务提交格式

提交到 HyperPod 管理队列的任务需要以下关键 label：

```yaml
# PyTorchJob metadata 上：
metadata:
  labels:
    kueue.x-k8s.io/queue-name: hyperpod-ns-<team>-localqueue
    kueue.x-k8s.io/priority-class: <priority>-priority

# Pod template 上也需要（ValidatingAdmissionPolicy 要求）：
spec:
  pytorchReplicaSpecs:
    Master:
      template:
        metadata:
          labels:
            kueue.x-k8s.io/queue-name: hyperpod-ns-<team>-localqueue
```

---

## 4. Demo 执行步骤与结果

### Step 1: Training 团队提交训练任务（8 GPU）

```bash
kubectl apply -f 01-training-team-train-job.yaml
```

- **优先级**: training-priority (70)
- **请求**: 8 GPU (1 台 p4d)
- **结果**: Admitted，使用自有配额

```
Training CQ: GPU total=8, borrowed=0   ← 使用了 8/16 自有配额
Inference CQ: GPU total=0, borrowed=0
```

### Step 2: Inference 团队提交推理任务（8 GPU）

```bash
kubectl apply -f 02-inference-team-serve-job.yaml
```

- **优先级**: inference-priority (100)
- **请求**: 8 GPU (1 台 p4d)
- **结果**: Admitted，使用自有配额

```
Training CQ: GPU total=8,  borrowed=0   ← Training 用了 1 台
Inference CQ: GPU total=8, borrowed=0   ← Inference 用了 1 台
空闲: 1 台 p4d（属于 Training 未使用的配额）
```

### Step 3: Inference 团队提交实验任务（8 GPU）— 触发借用

```bash
kubectl apply -f 04-inference-team-experiment-job.yaml
```

- **优先级**: experimentation-priority (80)
- **请求**: 8 GPU (1 台 p4d)
- **结果**: Admitted，**借用 Training 空闲的 8 GPU**

```
Training CQ: GPU total=8,  borrowed=0
Inference CQ: GPU total=16, borrowed=8   ← 借用了 Training 空闲的 8 GPU！
```

> Inference 团队自有配额只有 8 GPU，但通过 `LendAndBorrow` 策略，借用了 Training 团队未使用的 8 GPU 配额。集群利用率从 67% 提升到 100%。

### Step 4: Training 团队提交预训练任务（8 GPU）— 触发抢占

```bash
kubectl apply -f 05-training-team-pretrain-job.yaml
```

- **优先级**: training-priority (70)
- **请求**: 8 GPU (1 台 p4d)
- **结果**: Admitted，**回收被 Inference 借走的资源，Inference 实验任务被抢占**

```
Training CQ: GPU total=16, borrowed=0   ← Training 回收了全部 16 GPU 自有配额
Inference CQ: GPU total=8,  borrowed=0   ← 借用归还，实验任务被抢占
Inference experiment-job: Admitted=False  ← 被抢占，变为 Pending 排队
```

> Training 团队需要使用自己的配额，系统自动抢占了 Inference 借用的资源（`reclaimWithinCohort: Any`）。Inference 实验任务回到排队状态，等待有可用资源时重新调度。

---

## 5. 最终状态

```
┌─────────────────────────────────────────────────────────────────────────────┐
│  Step │ 任务         │ 团队       │ 优先级  │ 状态      │ GPU │ 说明         │
├───────┼──────────────┼────────────┼─────────┼───────────┼─────┼──────────────┤
│  1    │ 训练任务     │ Training   │ 70      │ Running   │  8  │ 自有配额     │
│  2    │ 推理任务     │ Inference  │ 100     │ Running   │  8  │ 自有配额     │
│  3    │ 实验任务     │ Inference  │ 80      │ Pending   │  -  │ 被抢占，排队 │
│  4    │ 预训练任务   │ Training   │ 70      │ Running   │  8  │ 回收配额     │
├───────┴──────────────┴────────────┴─────────┴───────────┴─────┴──────────────┤
│  Training CQ:  GPU total=16, borrowed=0, pending=0                          │
│  Inference CQ: GPU total=8,  borrowed=0, pending=1                          │
│  集群 GPU 利用率: 24/24 = 100%                                               │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## 6. 验证的核心 Governance 行为

### 6.1 配额保障（Quota Guarantee）

每个团队的 nominal 配额是保障的。Step 1 和 Step 2 中，两个团队的任务都能立即 Admitted 并运行，无需排队。

### 6.2 资源借用（Borrowing）

Step 3 中，Inference 团队自有配额已满（8/8 GPU），但 Training 团队还有 8 GPU 空闲。Kueue 通过 cohort 内的 `LendAndBorrow` 策略，允许 Inference 借用这 8 GPU，将集群利用率从 67% 提升到 100%。

关键配置：
- ClusterQueue 的 `borrowingLimit` 控制最大借用量
- Compute Quota 的 `AbsoluteBorrowLimits` 控制每个实例类型的借用上限
- 共享策略 `LendAndBorrow` 表示可借可借

### 6.3 资源抢占（Preemption）

Step 4 中，Training 团队提交新任务需要使用自己的配额，但该配额已被 Inference 借走。Kueue 自动触发抢占：

1. Training 的预训练任务请求 8 GPU
2. Kueue 发现 Training 的 nominal 配额有 8 GPU 被 Inference 借用
3. 通过 `reclaimWithinCohort: Any` 策略回收资源
4. Inference 实验任务被驱逐（Admitted=False），回到 Pending 队列
5. Training 预训练任务获得资源并开始运行

关键配置：
- `reclaimWithinCohort: Any` — 可以回收被借走的任何资源
- `borrowWithinCohort: LowerPriority` — 借用时只能抢占更低优先级的任务
- `PreemptTeamTasks: LowerPriority` — 团队内也支持优先级抢占

---

## 7. 进阶测试：防止借用任务被抢占

### 问题

在 Step 3-4 中，Inference 借用了 Training 的空闲 GPU，但 Training 提交新任务后直接回收了资源，Inference 任务被抢占。即使 Inference 使用了最高优先级 `inference-priority (100)`，仍然会被抢占。

原因是 Kueue 有**两种不同的抢占机制**：

| 策略 | 含义 | 默认值 | 触发场景 |
|------|------|--------|----------|
| `borrowWithinCohort` | 借用时能否抢占别人的借用任务 | `LowerPriority` | 团队 A 想借用资源，但被团队 B 借走了 |
| `reclaimWithinCohort` | 回收自己被借走的配额时 | **`Any`** | 团队 A 要用自己的配额，但被别人借走了 |

当 `reclaimWithinCohort: Any` 时，团队回收自己的配额**无视优先级**，强制驱逐借用者。

### 解决方案

将 Training CQ 的 `reclaimWithinCohort` 改为 `LowerPriority`：

```bash
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge \
  -p '{"spec":{"preemption":{"reclaimWithinCohort":"LowerPriority"}}}'
```

修改后，Training 回收配额时**只能抢占优先级更低的借用任务**。如果 Inference 用 `inference-priority (100)` 借用，Training (70) 无法抢占。

### Step 5: Inference 高优先级借用（inference-priority 100）

```bash
kubectl apply -f 06-inference-team-high-priority-borrow.yaml
```

- **优先级**: inference-priority (100) — 最高
- **结果**: Admitted，借用 Training 空闲的 8 GPU

```
Inference CQ: GPU total=16, borrowed=8   ← 借用成功
```

### Step 6: Training 尝试回收（training-priority 70）— 预期无法抢占

```bash
kubectl apply -f 07-training-team-try-reclaim.yaml
```

- **优先级**: training-priority (70) — 低于 Inference 的 100
- **结果**: **无法抢占**，Training 任务排队等待

```
Inference CQ: GPU total=16, borrowed=8   ← 借用保持，未被抢占！
Training CQ:  GPU total=8,  borrowed=0, pending=1  ← Training 排队
```

### 对比总结

```
┌──────────────────────────────────────────────────────────────────────────────────┐
│  reclaimWithinCohort: Any (默认)     │  reclaimWithinCohort: LowerPriority       │
├──────────────────────────────────────┼───────────────────────────────────────────┤
│  Inference 借用 (priority=100)       │  Inference 借用 (priority=100)            │
│  Training 提交 (priority=70)         │  Training 提交 (priority=70)              │
│  → Training 强制回收，Inference 驱逐  │  → Training 无法抢占 (70<100)，排队等待   │
│  适用: 配额严格保障场景               │  适用: 高优先级任务不可中断场景            │
└──────────────────────────────────────┴───────────────────────────────────────────┘
```

### 完整 Demo 最终状态（6 步）

```
┌────────────────────────────────────────────────────────────────────────────────────┐
│ Step │ 任务             │ 团队      │ 优先级 │ 状态    │ GPU │ 说明                │
├──────┼──────────────────┼───────────┼────────┼─────────┼─────┼─────────────────────┤
│  1   │ 训练任务         │ Training  │ 70     │ Running │  8  │ 自有配额            │
│  2   │ 推理任务         │ Inference │ 100    │ Running │  8  │ 自有配额            │
│  3   │ 实验任务(低优先级)│ Inference │ 80     │ 被抢占  │  -  │ reclaimAny 下被回收 │
│  4   │ 预训练任务       │ Training  │ 70     │ Running │  8  │ 强制回收配额        │
│  5   │ 借用任务(高优先级)│ Inference │ 100    │ Running │  8  │ 高优先级借用        │
│  6   │ 回收任务         │ Training  │ 70     │ Pending │  -  │ 无法抢占，排队      │
├──────┴──────────────────┴───────────┴────────┴─────────┴─────┴─────────────────────┤
│  Step 3-4: reclaimWithinCohort=Any        → Inference 被抢占                      │
│  Step 5-6: reclaimWithinCohort=LowerPri   → Inference 不被抢占                    │
└────────────────────────────────────────────────────────────────────────────────────┘
```

---

## 8. 进阶测试：用更高优先级回收被保护的借用资源

### 场景

在 Step 5-6 中，`reclaimWithinCohort: LowerPriority` 保护了 Inference 的高优先级借用任务（100），Training 用 `training-priority (70)` 无法回收。

但如果 Training 团队确实有紧急需求，可以通过提交**更高优先级**的任务来回收资源。

### 前提：创建更高优先级

当前最高优先级是 `inference-priority (100)`，需要创建一个新的：

```bash
kubectl apply -f - <<'EOF'
apiVersion: kueue.x-k8s.io/v1beta1
kind: WorkloadPriorityClass
metadata:
  name: urgent-priority
value: 200
description: "Urgent priority - can reclaim any borrowed resource"
EOF
```

| 优先级类 | 权重 | 说明 |
|----------|------|------|
| urgent-priority | 200 | 紧急任务，新增 |
| inference-priority | 100 | 推理任务 |
| experimentation-priority | 80 | 实验任务 |
| training-priority | 70 | 训练任务 |
| fine-tuning-priority | 60 | 微调任务 |

### Step 7: Training 用 urgent-priority (200) 回收

前置状态（延续 Step 5-6）：
- `reclaimWithinCohort: LowerPriority` 已生效
- Inference 用 `inference-priority (100)` 借用了 Training 的 8 GPU
- Training 用 `training-priority (70)` 无法回收，在排队

```bash
kubectl apply -f 08-training-team-urgent-reclaim.yaml
```

- **优先级**: urgent-priority (200) — 高于 Inference 的 100
- **结果**: **成功回收**，Inference 借用任务被抢占

```
Training CQ: GPU total=16, borrowed=0   ← Training 回收成功
Inference CQ: GPU total=8,  borrowed=0   ← Inference 借用任务被驱逐
Inference high-pri-borrow: Admitted=False ← 被抢占
Training urgent-reclaim: Admitted=True   ← 获得资源
```

### 三种优先级回收对比

```
┌──────────────────────────────────────────────────────────────────────────────────────┐
│  reclaimWithinCohort: LowerPriority 下，不同优先级的回收效果                           │
├──────────────────────────────────┬──────────────────┬────────────────────────────────┤
│ Training 提交的优先级             │ vs Inference(100)│ 结果                           │
├──────────────────────────────────┼──────────────────┼────────────────────────────────┤
│ training-priority (70)           │  70 < 100        │ 无法回收，Training 排队         │
│ inference-priority (100)         │  100 = 100       │ 无法回收（需严格大于）           │
│ urgent-priority (200)            │  200 > 100       │ 成功回收，Inference 被驱逐      │
└──────────────────────────────────┴──────────────────┴────────────────────────────────┘
```

### 小结

`reclaimWithinCohort: LowerPriority` 并不意味着团队永远拿不回自己的配额。它提供了一个**基于优先级的协商机制**：

- 日常低优先级任务 → 不打扰借用者，排队等待
- 紧急高优先级任务 → 可以回收，但需要显式使用更高优先级提交

这比默认的 `Any`（无条件回收）更灵活，也比完全不能回收更实际。

---

## 9. 团队资源隔离机制

### 问题

在使用 Task Governance 期间，如何保证各团队只能使用自己的资源队列，而不能通过修改 YAML 提交到其他团队？

### 验证：跨团队提交测试

在 `hyperpod-ns-inference` namespace 中提交任务，但引用 Training 的队列：

```yaml
metadata:
  namespace: hyperpod-ns-inference
  labels:
    kueue.x-k8s.io/queue-name: hyperpod-ns-training-localqueue  # 引用别的团队
```

结果：

```
Message: LocalQueue hyperpod-ns-training-localqueue doesn't exist
Reason: Inadmissible
```

Kueue 直接拒绝 — 因为 `hyperpod-ns-training-localqueue` 只存在于 `hyperpod-ns-training` namespace 中，在 `hyperpod-ns-inference` 下找不到。

### 三层隔离机制

HyperPod Task Governance 通过三层机制确保团队资源隔离：

#### 第 1 层：LocalQueue namespace 隔离（Kueue 自动生效）

LocalQueue 是 **namespace 级别资源**，每个团队的 LocalQueue 只存在于对应的 namespace 中：

```
hyperpod-ns-training/hyperpod-ns-training-localqueue    → 只有 Training namespace 可见
hyperpod-ns-inference/hyperpod-ns-inference-localqueue   → 只有 Inference namespace 可见
```

跨 namespace 引用其他团队的 LocalQueue 会直接失败（`doesn't exist`）。

#### 第 2 层：ClusterQueue namespaceSelector（Kueue 自动生效）

每个 ClusterQueue 通过 `namespaceSelector` 绑定到特定 namespace：

```yaml
# Training ClusterQueue 配置
spec:
  namespaceSelector:
    matchLabels:
      kubernetes.io/metadata.name: hyperpod-ns-training  # 只接受 Training namespace
```

即使绕过了 LocalQueue，ClusterQueue 也只接受来自匹配 namespace 的 workload。

#### 第 3 层：Kubernetes RBAC（需要管理员手动配置）

前两层是 HyperPod 创建 Policy 时自动生成的。第三层需要管理员为每个团队配置 RBAC，限制用户只能在自己的 namespace 操作。

参考文档：[SageMaker HyperPod CLI - Create Team Role](https://github.com/aws/sagemaker-hyperpod-cli/tree/main/helm_chart#5-create-team-role)

示例 RBAC 配置：

```yaml
# 限制 Training 团队用户只能在 hyperpod-ns-training 下操作
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: training-team-binding
  namespace: hyperpod-ns-training
subjects:
- kind: User
  name: training-user
roleRef:
  kind: ClusterRole
  name: hyperpod-team-role
  apiGroup: rbac.authorization.k8s.io
```

#### 隔离机制总览

| 层级 | 机制 | 防止什么 | 状态 |
|------|------|----------|------|
| **Kueue** | LocalQueue namespace 隔离 | 跨 namespace 引用别的团队队列 | 自动生效 |
| **Kueue** | ClusterQueue namespaceSelector | 跨 namespace 的 workload 不被接纳 | 自动生效 |
| **K8s** | RBAC RoleBinding | 用户只能在自己的 namespace 操作 | 需手动配置 |

#### 第 4 层：ValidatingAdmissionPolicy（Kueue 自动生效）

HyperPod 还创建了 `ValidatingAdmissionPolicy`，要求所有提交的工作负载（PyTorchJob、Job、Pod 等）**必须携带 `kueue.x-k8s.io/queue-name` label**，否则直接拒绝创建：

```
The label 'kueue.x-k8s.io/queue-name' is either missing or does not have a value set.
```

这确保任何任务都必须通过 Kueue 队列提交，不能绕过 governance 直接调度。

---

## 10. 注意事项：kubectl patch 修改与 SageMaker API 覆盖风险

### SageMaker API 与 Kueue 参数对应关系

HyperPod Task Governance 通过 SageMaker API 管理 Kueue 资源，但**并非所有 Kueue 参数都暴露在 SageMaker API 中**：

| 参数 | SageMaker API | 修改方式 | 默认值 |
|------|:---:|---|---|
| PreemptTeamTasks | ✅ | `CreateComputeQuota` / `UpdateComputeQuota` | LowerPriority |
| Strategy (Lend/DontLend/LendAndBorrow) | ✅ | `ResourceSharingConfig.Strategy` | LendAndBorrow |
| BorrowLimit / AbsoluteBorrowLimits | ✅ | `ResourceSharingConfig` | — |
| **reclaimWithinCohort** | ❌ | 仅 `kubectl patch ClusterQueue` | **Any** |
| **borrowWithinCohort** | ❌ | 仅 `kubectl patch ClusterQueue` | **LowerPriority** |

### kubectl patch 被覆盖的风险

通过 `kubectl patch` 修改 ClusterQueue 的 `reclaimWithinCohort` / `borrowWithinCohort` 后，以下操作**可能导致修改被还原为默认值**：

1. **通过 SageMaker Console/API 执行 `UpdateComputeQuota`** — 最常见的触发场景
2. **Task Governance Add-on 升级** — 升级可能重新生成 CQ 配置
3. **SageMaker 控制面 reconciliation** — 偶发的自动同步

### 建议

- **记录所有 kubectl patch 变更**，以便被覆盖后快速恢复
- **避免在 kubectl patch 后立即通过 Console 修改同一个 Compute Quota**
- 可编写自动化脚本定期检查配置并自动恢复：

```bash
#!/bin/bash
# check-and-restore-preemption.sh
EXPECTED="LowerPriority"
ACTUAL=$(kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
  -o jsonpath='{.spec.preemption.reclaimWithinCohort}')

if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "WARNING: reclaimWithinCohort was reset to '$ACTUAL', restoring to '$EXPECTED'"
  kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
    --type=merge -p "{\"spec\":{\"preemption\":{\"reclaimWithinCohort\":\"$EXPECTED\"}}}"
fi
```

- 关注 SageMaker API 后续版本是否会新增 `reclaimWithinCohort` / `borrowWithinCohort` 参数

### 待验证

需要实际测试确认：执行 `UpdateComputeQuota` 后，kubectl patch 修改的 `reclaimWithinCohort` 是否确实被覆盖。
参见 [覆盖测试文档](./test-override-preemption-config.md)。

---

## 11. 清理

```bash
# 删除所有任务
kubectl delete pytorchjob --all -n hyperpod-ns-training
kubectl delete pytorchjob --all -n hyperpod-ns-inference

# 删除 policies（如需要）
# 先删 Compute Allocation，再删 Cluster Policy
aws sagemaker delete-compute-quota --compute-quota-id <training-quota-id>
aws sagemaker delete-compute-quota --compute-quota-id <inference-quota-id>
aws sagemaker delete-cluster-scheduler-config --cluster-scheduler-config-id <config-id>
```
