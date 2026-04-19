# 测试：kubectl patch 修改是否会被 SageMaker API 覆盖

## 1. 测试目标

验证通过 `kubectl patch` 修改的 ClusterQueue preemption 配置（`reclaimWithinCohort`、`borrowWithinCohort`），
在执行 SageMaker API `UpdateComputeQuota` 后是否会被还原为默认值。

## 2. 测试环境

| 项目 | 值 |
|------|-----|
| HyperPod 集群 | `hp-cluster-hypd-ohio-0225` |
| EKS 集群 | `eks-cluster-hypd-ohio-0225` |
| Region | us-east-2 |
| 测试 CQ | `hyperpod-ns-training-clusterqueue` |

## 3. 测试步骤

### Step 1: 记录当前默认值

```bash
echo "=== Step 1: 记录 CQ 默认 preemption 配置 ==="
kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
  -o jsonpath='{.spec.preemption}' | python3 -m json.tool
```

预期默认值：
```json
{
    "borrowWithinCohort": {
        "maxPriorityThreshold": null,
        "policy": "LowerPriority"
    },
    "reclaimWithinCohort": "Any",
    "withinClusterQueue": "LowerPriority"
}
```

### Step 2: 通过 kubectl patch 修改 reclaimWithinCohort

```bash
echo "=== Step 2: Patch reclaimWithinCohort 为 LowerPriority ==="
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge \
  -p '{"spec":{"preemption":{"reclaimWithinCohort":"LowerPriority"}}}'

echo "=== 验证 patch 生效 ==="
kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
  -o jsonpath='{.spec.preemption.reclaimWithinCohort}'
# 预期: LowerPriority
```

### Step 3: 通过 SageMaker API 执行 UpdateComputeQuota（不改变实质内容）

```bash
echo "=== Step 3: 执行 UpdateComputeQuota（保持原配置不变） ==="

# 先获取 training-policy 的 quota ID
QUOTA_ID=$(aws sagemaker list-compute-quotas \
  --cluster-arn "arn:aws:sagemaker:us-east-2:596899493901:cluster/i8rs9stwu895" \
  --query "ComputeQuotaSummaries[?Name=='training-policy'].ComputeQuotaId" \
  --output text)

echo "Quota ID: $QUOTA_ID"

# 执行 update（使用完全相同的配置，仅触发 reconciliation）
aws sagemaker update-compute-quota \
  --compute-quota-id "$QUOTA_ID" \
  --compute-quota-config '{
    "ComputeQuotaResources": [{"InstanceType": "ml.p4d.24xlarge", "Count": 2}],
    "ResourceSharingConfig": {
      "Strategy": "LendAndBorrow",
      "AbsoluteBorrowLimits": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}]
    },
    "PreemptTeamTasks": "LowerPriority"
  }'
```

### Step 4: 检查 patch 是否被覆盖

```bash
echo "=== Step 4: 检查 reclaimWithinCohort 是否被还原 ==="

# 等待 SageMaker reconciliation 完成（可能需要几秒到几分钟）
for i in 1 2 3 4 5; do
  sleep 10
  CURRENT=$(kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
    -o jsonpath='{.spec.preemption.reclaimWithinCohort}')
  echo "Check $i (${i}0s): reclaimWithinCohort = $CURRENT"
  if [ "$CURRENT" = "Any" ]; then
    echo ">>> 被覆盖！reclaimWithinCohort 已还原为 Any"
    break
  fi
done

echo ""
echo "=== 完整 preemption 配置 ==="
kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
  -o jsonpath='{.spec.preemption}' | python3 -m json.tool
```

### Step 5: 测试 Add-on 是否也会触发覆盖（可选）

```bash
echo "=== Step 5 (可选): 重新 patch 后测试 describe-addon ==="

# 重新 patch
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge \
  -p '{"spec":{"preemption":{"reclaimWithinCohort":"LowerPriority"}}}'

# 触发 addon describe（不会更新，但检查是否有副作用）
aws eks describe-addon \
  --region us-east-2 \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --addon-name amazon-sagemaker-hyperpod-taskgovernance

sleep 30

CURRENT=$(kubectl get clusterqueue hyperpod-ns-training-clusterqueue \
  -o jsonpath='{.spec.preemption.reclaimWithinCohort}')
echo "After describe-addon: reclaimWithinCohort = $CURRENT"
```

## 4. 预期结果记录

| 操作 | reclaimWithinCohort 之前 | 之后 | 是否被覆盖 |
|------|:---:|:---:|:---:|
| kubectl patch | Any | LowerPriority | — (手动修改) |
| UpdateComputeQuota (相同配置) | LowerPriority | ? | **待验证** |
| UpdateComputeQuota (改变配置) | LowerPriority | ? | **待验证** |
| Add-on describe (只读) | LowerPriority | ? | **待验证** |
| Add-on update/upgrade | LowerPriority | ? | **待验证** |

## 5. 一键测试脚本

```bash
#!/bin/bash
# test-preemption-override.sh
# 一键执行覆盖测试

set -e

CLUSTER_ARN="arn:aws:sagemaker:us-east-2:596899493901:cluster/i8rs9stwu895"
CQ_NAME="hyperpod-ns-training-clusterqueue"
FIELD=".spec.preemption.reclaimWithinCohort"

echo "============================================"
echo " reclaimWithinCohort Override Test"
echo "============================================"

# Step 1: Record default
DEFAULT=$(kubectl get clusterqueue $CQ_NAME -o jsonpath="{$FIELD}")
echo "[1/4] Default value: $DEFAULT"

# Step 2: Patch
kubectl patch clusterqueue $CQ_NAME \
  --type=merge \
  -p '{"spec":{"preemption":{"reclaimWithinCohort":"LowerPriority"}}}' \
  > /dev/null 2>&1
PATCHED=$(kubectl get clusterqueue $CQ_NAME -o jsonpath="{$FIELD}")
echo "[2/4] After patch: $PATCHED"

# Step 3: Trigger UpdateComputeQuota
QUOTA_ID=$(aws sagemaker list-compute-quotas \
  --cluster-arn "$CLUSTER_ARN" \
  --query "ComputeQuotaSummaries[?Name=='training-policy'].ComputeQuotaId" \
  --output text)

echo "[3/4] Executing UpdateComputeQuota (quota=$QUOTA_ID)..."
aws sagemaker update-compute-quota \
  --compute-quota-id "$QUOTA_ID" \
  --compute-quota-config '{
    "ComputeQuotaResources": [{"InstanceType": "ml.p4d.24xlarge", "Count": 2}],
    "ResourceSharingConfig": {
      "Strategy": "LendAndBorrow",
      "AbsoluteBorrowLimits": [{"InstanceType": "ml.p4d.24xlarge", "Count": 1}]
    },
    "PreemptTeamTasks": "LowerPriority"
  }' > /dev/null 2>&1

# Step 4: Poll for changes
echo "[4/4] Polling for changes..."
OVERRIDDEN=false
for i in $(seq 1 12); do
  sleep 10
  CURRENT=$(kubectl get clusterqueue $CQ_NAME -o jsonpath="{$FIELD}")
  echo "  Check $i (${i}0s): reclaimWithinCohort = $CURRENT"
  if [ "$CURRENT" = "Any" ]; then
    OVERRIDDEN=true
    break
  fi
done

echo ""
echo "============================================"
echo " Test Result"
echo "============================================"
if [ "$OVERRIDDEN" = true ]; then
  echo " CONFIRMED: kubectl patch IS overridden by UpdateComputeQuota"
  echo " reclaimWithinCohort: LowerPriority → Any (restored to default)"
else
  echo " NOT overridden (within 2 minutes): kubectl patch survived UpdateComputeQuota"
  echo " Current: reclaimWithinCohort = $CURRENT"
  echo " Note: may still be overridden on longer reconciliation cycle or addon upgrade"
fi

echo ""
echo "Full preemption config:"
kubectl get clusterqueue $CQ_NAME -o jsonpath='{.spec.preemption}' | python3 -m json.tool
```

## 6. 清理

```bash
# 无论结果如何，确保 reclaimWithinCohort 恢复为期望值
# 如果你需要 LowerPriority:
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge -p '{"spec":{"preemption":{"reclaimWithinCohort":"LowerPriority"}}}'

# 如果你需要恢复默认 Any:
kubectl patch clusterqueue hyperpod-ns-training-clusterqueue \
  --type=merge -p '{"spec":{"preemption":{"reclaimWithinCohort":"Any"}}}'
```
