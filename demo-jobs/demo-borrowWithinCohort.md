# borrowWithinCohort 验证 Demo

## 1. 背景

已有 Demo (Step 1-8) 验证了以下 Governance 行为：

| 策略 | 含义 | 已验证 |
|------|------|--------|
| `reclaimWithinCohort: Any` | 无条件回收被借走的自有配额 | ✅ Step 3-4 |
| `reclaimWithinCohort: LowerPriority` | 按优先级回收被借走的自有配额 | ✅ Step 5-8 |
| `PreemptTeamTasks: LowerPriority` | 团队内高优先级抢占低优先级 | ✅ (隐含) |
| **`borrowWithinCohort: LowerPriority`** | **借用时抢占其他队列的借用任务** | ❌ 未验证 |

本 Demo 专门验证 `borrowWithinCohort: LowerPriority`。

---

## 2. borrowWithinCohort vs reclaimWithinCohort 区别

```
reclaimWithinCohort (回收):
  请求方在 Nominal 配额以下 → 要拿回被别人借走的自有资源
  类比: "这是我的钱，你借了请还给我"

borrowWithinCohort (借用竞争):
  请求方已在 Nominal 配额以上 → 想借更多资源，但空闲资源已被别人借走
  类比: "我们都在找银行借钱，我的优先级比你高，这笔贷款应该给我"
```

**触发条件差异：**

| | reclaimWithinCohort | borrowWithinCohort |
|---|---|---|
| 请求方状态 | 低于 Nominal（要回自己的） | 高于或等于 Nominal（要借更多） |
| 目标 | 回收被借走的自有配额 | 抢占别人的借用资源 |
| 已有 Demo | Step 3-8 | 本 Demo |

---

## 3. 为什么现有环境无法直接验证

现有配额：
```
Training:  16 GPU (2 × p4d)  ─┐
Inference:  8 GPU (1 × p4d)  ─┤ 总计 24 GPU = 集群总容量
                               └──────────────────────────
```

`borrowWithinCohort` 要求请求方已超过 Nominal 需要借用，同时另一个队列也在借用。
但 24 GPU 全部分配给了两个团队，**不可能两个团队同时超过各自的 Nominal**。

因此需要临时调整配额，腾出空闲资源让两个团队竞争借用。

---

## 4. 环境准备

### 4.1 临时调整 Training 配额为 8 GPU

通过 SageMaker API 更新 Training 的 Compute Quota：

```bash
# 方式一：通过 SageMaker API（推荐，保持与 HyperPod 管理一致）
aws sagemaker update-compute-quota \
  --compute-quota-id <training-quota-id> \
  --compute-quota-config '{
    "ComputeQuotaResources": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}],
    "ResourceSharingConfig": {
      "Strategy": "LendAndBorrow",
      "AbsoluteBorrowLimits": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}]
    },
    "PreemptTeamTasks": "LowerPriority"
  }'
```

```bash
# 方式二：直接 patch ClusterQueue（快速验证，但可能被 SageMaker 覆盖）
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge \
  -p '{
    "spec": {
      "resourceGroups": [{
        "coveredResources": ["cpu","memory","nvidia.com/gpu","vpc.amazonaws.com/efa"],
        "flavors": [{
          "name": "ml.p4d.24xlarge",
          "resources": [
            {"name": "cpu",                   "nominalQuota": "96"},
            {"name": "memory",                "nominalQuota": "1100Gi"},
            {"name": "nvidia.com/gpu",        "nominalQuota": "8"},
            {"name": "vpc.amazonaws.com/efa", "nominalQuota": "4"}
          ]
        }]
      }]
    }
  }'
```

### 4.2 验证配额调整

```bash
# 检查 Training CQ 的 nominal 配额
kubectl get clusterqueue hyperpod-ns-training-clusterqueue -o jsonpath='{.spec.resourceGroups[0].flavors[0].resources}' | python3 -m json.tool

# 预期: nvidia.com/gpu nominalQuota = 8 (原来是 16)
```

### 4.3 确认 borrowWithinCohort 设置

```bash
# 检查两个 CQ 的 preemption 配置
kubectl get clusterqueue hyperpod-ns-training-clusterqueue -o jsonpath='{.spec.preemption}' | python3 -m json.tool
kubectl get clusterqueue hyperpod-ns-inference-clusterqueue -o jsonpath='{.spec.preemption}' | python3 -m json.tool

# 确认包含: "borrowWithinCohort": "LowerPriority"
# 如果不是，手动 patch:
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge -p '{"spec":{"preemption":{"borrowWithinCohort":"LowerPriority"}}}'
kubectl patch clusterqueue hyperpod-ns-inference-clusterqueue \
  --type=merge -p '{"spec":{"preemption":{"borrowWithinCohort":"LowerPriority"}}}'
```

调整后的配额：
```
Training:   8 GPU (1 × p4d)  ─┐
Inference:  8 GPU (1 × p4d)  ─┤ 总计 16 GPU，集群有 24 GPU
                               └──── 空闲 8 GPU 可被竞争借用
```

---

## 5. 执行步骤

### Step 1: Training 填满自有配额 (8 GPU)

```bash
kubectl apply -f 09a-training-fill-quota.yaml
```

```
Training CQ:  GPU used=8, borrowed=0  ← 自有配额 8/8 已满
Inference CQ: GPU used=0, borrowed=0
空闲: 16 GPU (Inference 8 + 未分配 8)
```

### Step 2: Inference 填满自有配额 (8 GPU)

```bash
kubectl apply -f 09b-inference-fill-quota.yaml
```

```
Training CQ:  GPU used=8,  borrowed=0  ← 自有配额 8/8
Inference CQ: GPU used=8,  borrowed=0  ← 自有配额 8/8
空闲: 8 GPU (未分配，Cohort 内可借用)
```

### Step 3: Training 以低优先级借用 8 GPU

```bash
kubectl apply -f 09c-training-low-pri-borrow.yaml
```

- **优先级**: fine-tuning-priority (60) — 最低
- **结果**: Admitted，Training 借用空闲的 8 GPU

```
Training CQ:  GPU used=16, borrowed=8   ← 8 own + 8 borrowed (priority=60)
Inference CQ: GPU used=8,  borrowed=0
集群: 24/24 GPU = 100% 利用率，空闲 0
```

### Step 4: Inference 以高优先级尝试借用 — 触发 borrowWithinCohort

```bash
kubectl apply -f 09d-inference-high-pri-borrow.yaml
```

- **优先级**: inference-priority (100) — 高于 Training 借用任务的 60
- **触发**: `borrowWithinCohort: LowerPriority`
  - Inference 需要借用 (已超过自身 Nominal 8 GPU)
  - Training 正在借用 8 GPU (priority=60)
  - Inference priority (100) > Training borrowed priority (60)
  - → 抢占 Training 的低优先级借用任务

**预期结果**:

```
Training  training-fill-quota:     Running (8 GPU, own)
Training  training-low-pri-borrow: Admitted=False → Pending (被抢占!)
Inference inference-fill-quota:    Running (8 GPU, own)
Inference inference-high-pri-borrow: Running (8 GPU, borrowed)

Training CQ:  GPU used=8,  borrowed=0, pending=1
Inference CQ: GPU used=16, borrowed=8
集群: 24/24 GPU = 100%
```

### 验证命令

```bash
# 查看所有 workload 状态
kubectl get workloads -A -o wide

# 查看 ClusterQueue 资源使用
kubectl get clusterqueue -o custom-columns=\
NAME:.metadata.name,\
GPU_USED:.status.flavorsUsage[0].resources[2].total,\
GPU_BORROWED:.status.flavorsUsage[0].resources[2].borrowed,\
PENDING:.status.pendingWorkloads

# 查看被抢占的任务
kubectl get pytorchjob -n hyperpod-ns-training training-low-pri-borrow -o jsonpath='{.status.conditions}' | python3 -m json.tool
```

---

## 6. 结果分析

### borrowWithinCohort: LowerPriority 行为确认

```
┌─────────────────────────────────────────────────────────────────────────────────┐
│  Inference 借用请求 (priority=100)                                              │
│       ↓                                                                        │
│  Kueue 检查 Cohort 内是否有可抢占的借用任务                                       │
│       ↓                                                                        │
│  发现 Training 的 low-pri-borrow (priority=60) 正在借用 8 GPU                    │
│       ↓                                                                        │
│  100 > 60 → borrowWithinCohort: LowerPriority 条件满足                          │
│       ↓                                                                        │
│  抢占 Training 的借用任务，释放 8 GPU                                             │
│       ↓                                                                        │
│  Inference 获得 8 GPU 借用                                                      │
└─────────────────────────────────────────────────────────────────────────────────┘
```

### 与 reclaimWithinCohort 的对比

| 场景 | 策略 | 请求方状态 | 结果 |
|------|------|-----------|------|
| Step 4 (原 Demo) | reclaimWithinCohort: Any | Training 低于 Nominal → 回收自有配额 | 无视优先级强制回收 |
| Step 5-6 (原 Demo) | reclaimWithinCohort: LowerPriority | Training 低于 Nominal → 回收自有配额 | 按优先级决定是否回收 |
| **本 Demo Step 4** | **borrowWithinCohort: LowerPriority** | **Inference 高于 Nominal → 竞争借用** | **高优先级借用者抢占低优先级借用者** |

---

## 7. 清理

```bash
# 删除测试任务
kubectl delete pytorchjob training-fill-quota -n hyperpod-ns-training
kubectl delete pytorchjob training-low-pri-borrow -n hyperpod-ns-training
kubectl delete pytorchjob inference-fill-quota -n hyperpod-ns-inference
kubectl delete pytorchjob inference-high-pri-borrow -n hyperpod-ns-inference

# 恢复 Training 配额为 2×p4d (16 GPU)
# 方式一：通过 SageMaker API
aws sagemaker update-compute-quota \
  --compute-quota-id <training-quota-id> \
  --compute-quota-config '{
    "ComputeQuotaResources": [{"InstanceType": "ml.p4d.24xlarge", "Count": 2}],
    "ResourceSharingConfig": {
      "Strategy": "LendAndBorrow",
      "AbsoluteBorrowLimits": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}]
    },
    "PreemptTeamTasks": "LowerPriority"
  }'

# 方式二：kubectl patch
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge \
  -p '{
    "spec": {
      "resourceGroups": [{
        "coveredResources": ["cpu","memory","nvidia.com/gpu","vpc.amazonaws.com/efa"],
        "flavors": [{
          "name": "ml.p4d.24xlarge",
          "resources": [
            {"name": "cpu",                   "nominalQuota": "192"},
            {"name": "memory",                "nominalQuota": "2200Gi"},
            {"name": "nvidia.com/gpu",        "nominalQuota": "16"},
            {"name": "vpc.amazonaws.com/efa", "nominalQuota": "8"}
          ]
        }]
      }]
    }
  }'

# 验证恢复
kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
  -o jsonpath='{.spec.resourceGroups[0].flavors[0].resources[2]}' | python3 -m json.tool
# 预期: nominalQuota = 16
```
