# HyperPod Task Governance — 团队 RBAC 配置指南

## 1. 概述

HyperPod Task Governance 通过 Kueue 的 LocalQueue namespace 隔离和 ClusterQueue namespaceSelector 自动实现了资源队列层面的团队隔离。但要实现**用户级别的访问控制**——确保团队成员只能在自己的 namespace 下操作——需要额外配置 Kubernetes RBAC。

本文档以 Training 和 Inference 两个团队为例，说明完整的 RBAC 配置流程。

### 前提条件

- HyperPod Task Governance addon 已安装
- Compute Quota（团队 Policy）已创建，对应的 namespace 已自动生成
- 有 EKS 集群管理员权限

### 环境信息

| 项目 | 值 |
|------|-----|
| EKS 集群 | `eks-cluster-hypd-ohio-0225` |
| Training namespace | `hyperpod-ns-training` |
| Inference namespace | `hyperpod-ns-inference` |

---

## 2. RBAC 架构

每个团队需要创建 4 个 RBAC 资源：

```
┌─────────────────────────────────────────────────────────────────┐
│  集群级别 (Cluster-scoped)                                       │
│                                                                  │
│  ClusterRole: hyperpod-ns-<team>-cluster-role                   │
│    └─ 权限: 查看 namespace、自己的 ClusterQueue、                 │
│             ResourceFlavor、WorkloadPriorityClass               │
│                                                                  │
│  ClusterRoleBinding: hyperpod-ns-<team>-cluster-role-binding    │
│    └─ 绑定到 Group: hyperpod-ns-<team>-namespace-level-group   │
├─────────────────────────────────────────────────────────────────┤
│  命名空间级别 (Namespace-scoped: hyperpod-ns-<team>)            │
│                                                                  │
│  Role: hyperpod-ns-<team>-namespace-role                        │
│    └─ 权限: 在自己的 namespace 内 CRUD                           │
│             PyTorchJob/Job/Pod/Workload/ConfigMap/Secret 等     │
│                                                                  │
│  RoleBinding: hyperpod-ns-<team>-namespace-role-binding         │
│    └─ 绑定到 Group: hyperpod-ns-<team>-namespace-level-group   │
└─────────────────────────────────────────────────────────────────┘
```

用户通过 EKS Access Entry 加入团队 Group，即可获得对应权限。

---

## 3. 创建团队 RBAC

### 方式一：使用 Helm Chart（推荐）

SageMaker HyperPod CLI 提供了现成的 Helm Chart：

```bash
# Training 团队
helm install training-rbac \
  helm_chart/HyperPodHelmChart/charts/team-role-and-bindings \
  --set computeQuotaTarget.targetId=training

# Inference 团队
helm install inference-rbac \
  helm_chart/HyperPodHelmChart/charts/team-role-and-bindings \
  --set computeQuotaTarget.targetId=inference
```

> Helm Chart 来源: https://github.com/aws/sagemaker-hyperpod-cli/tree/main/helm_chart

### 方式二：使用 kubectl apply

如果不使用 Helm，可以直接创建 YAML。

#### 3.1 Training 团队 RBAC

```bash
kubectl apply -f - <<'EOF'
# ============================================================
# Training 团队 — ClusterRole（集群级别只读权限）
# ============================================================
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: hyperpod-ns-training-cluster-role
rules:
  # 查看 namespace 列表
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["list", "get"]
  # 查看自己团队的 ClusterQueue（通过 resourceNames 限制只能看自己的）
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["clusterqueues"]
    resourceNames: ["hyperpod-ns-training-clusterqueue"]
    verbs: ["list", "get", "watch"]
  # 查看 ResourceFlavor 和优先级类（所有团队共享的集群资源）
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["resourceflavors", "workloadpriorityclasses"]
    verbs: ["list", "get", "watch"]
---
# ClusterRoleBinding: 绑定到 Training 团队 Group
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: hyperpod-ns-training-cluster-role-binding
subjects:
  - kind: Group
    name: hyperpod-ns-training-namespace-level-group
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: hyperpod-ns-training-cluster-role
  apiGroup: rbac.authorization.k8s.io
---
# ============================================================
# Training 团队 — Role（namespace 级别操作权限）
# ============================================================
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: hyperpod-ns-training
  name: hyperpod-ns-training-namespace-role
rules:
  # namespace 信息
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["get", "describe"]
  # 批处理任务
  - apiGroups: ["batch"]
    resources: ["jobs"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # Pod 操作
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["create", "get", "watch", "list"]
  # 节点和 Pod 状态（只读）
  - apiGroups: [""]
    resources: ["nodes", "nodes/status", "pods/status"]
    verbs: ["get", "list", "watch"]
  # Pod 日志
  - apiGroups: [""]
    resources: ["pods/log"]
    verbs: ["get", "list"]
  # Kubeflow PyTorchJob
  - apiGroups: ["kubeflow.org"]
    resources: ["pytorchjobs", "pytorchjobs/status"]
    verbs: ["get", "list", "watch", "create", "delete", "update"]
  # ServiceAccount（查看）
  - apiGroups: [""]
    resources: ["serviceaccounts"]
    verbs: ["get", "list"]
  # ConfigMap
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["create", "update", "get", "delete"]
  # Secret
  - apiGroups: [""]
    resources: ["secrets"]
    verbs: ["create", "get", "list", "delete"]
  # CRD 信息（只读）
  - apiGroups: ["apiextensions.k8s.io"]
    resources: ["customresourcedefinitions"]
    verbs: ["list", "get"]
  # Kueue Workload
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["workloads", "workloads/status"]
    verbs: ["get", "list", "watch", "patch"]
---
# RoleBinding: 绑定到 Training 团队 Group
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  namespace: hyperpod-ns-training
  name: hyperpod-ns-training-namespace-role-binding
subjects:
  - kind: Group
    name: hyperpod-ns-training-namespace-level-group
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: Role
  name: hyperpod-ns-training-namespace-role
  apiGroup: rbac.authorization.k8s.io
EOF
```

#### 3.2 Inference 团队 RBAC

```bash
kubectl apply -f - <<'EOF'
# ============================================================
# Inference 团队 — ClusterRole
# ============================================================
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: hyperpod-ns-inference-cluster-role
rules:
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["list", "get"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["clusterqueues"]
    resourceNames: ["hyperpod-ns-inference-clusterqueue"]
    verbs: ["list", "get", "watch"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["resourceflavors", "workloadpriorityclasses"]
    verbs: ["list", "get", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: hyperpod-ns-inference-cluster-role-binding
subjects:
  - kind: Group
    name: hyperpod-ns-inference-namespace-level-group
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: hyperpod-ns-inference-cluster-role
  apiGroup: rbac.authorization.k8s.io
---
# ============================================================
# Inference 团队 — Role
# ============================================================
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: hyperpod-ns-inference
  name: hyperpod-ns-inference-namespace-role
rules:
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["get", "describe"]
  - apiGroups: ["batch"]
    resources: ["jobs"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["create", "get", "watch", "list"]
  - apiGroups: [""]
    resources: ["nodes", "nodes/status", "pods/status"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["pods/log"]
    verbs: ["get", "list"]
  - apiGroups: ["kubeflow.org"]
    resources: ["pytorchjobs", "pytorchjobs/status"]
    verbs: ["get", "list", "watch", "create", "delete", "update"]
  - apiGroups: [""]
    resources: ["serviceaccounts"]
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["create", "update", "get", "delete"]
  - apiGroups: [""]
    resources: ["secrets"]
    verbs: ["create", "get", "list", "delete"]
  - apiGroups: ["apiextensions.k8s.io"]
    resources: ["customresourcedefinitions"]
    verbs: ["list", "get"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["workloads", "workloads/status"]
    verbs: ["get", "list", "watch", "patch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  namespace: hyperpod-ns-inference
  name: hyperpod-ns-inference-namespace-role-binding
subjects:
  - kind: Group
    name: hyperpod-ns-inference-namespace-level-group
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: Role
  name: hyperpod-ns-inference-namespace-role
  apiGroup: rbac.authorization.k8s.io
EOF
```

---

## 4. 创建团队 IAM Role 并绑定到 EKS

RBAC 创建后，需要为每个团队创建 IAM Role，并通过 EKS Access Entry 绑定到对应的 Kubernetes Group。

### 4.1 创建团队 IAM Role

每个团队需要一个 IAM Role，团队成员通过 assume role 获得对应的 K8s 权限。

#### Step 1: 创建信任策略

```bash
# 允许同账号下的 IAM 用户 assume 此 role
cat > /tmp/team-role-trust-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::<account-id>:root"
      },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF
```

> **说明**：`Principal` 设为 `root` 表示允许同账号下所有 IAM 实体 assume。生产环境建议限制为特定用户或 Group，例如：
> ```json
> "Principal": {
>   "AWS": [
>     "arn:aws:iam::<account-id>:user/alice",
>     "arn:aws:iam::<account-id>:role/SSOTeamARole"
>   ]
> }
> ```

#### Step 2: 创建 IAM Role

```bash
# Training 团队 Role
aws iam create-role \
  --role-name hyperpod-training-team-role \
  --assume-role-policy-document file:///tmp/team-role-trust-policy.json \
  --description "HyperPod Training team - access to hyperpod-ns-training namespace"

# Inference 团队 Role
aws iam create-role \
  --role-name hyperpod-inference-team-role \
  --assume-role-policy-document file:///tmp/team-role-trust-policy.json \
  --description "HyperPod Inference team - access to hyperpod-ns-inference namespace"
```

#### Step 3: 附加 EKS 访问权限

团队 IAM Role 需要 `eks:DescribeCluster` 权限才能生成 kubeconfig 连接集群：

```bash
cat > /tmp/eks-access-policy.json << 'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "eks:DescribeCluster",
        "eks:AccessKubernetesApi"
      ],
      "Resource": "arn:aws:eks:<region>:<account-id>:cluster/<eks-cluster-name>"
    }
  ]
}
EOF

# 附加到两个 Role
aws iam put-role-policy \
  --role-name hyperpod-training-team-role \
  --policy-name eks-access \
  --policy-document file:///tmp/eks-access-policy.json

aws iam put-role-policy \
  --role-name hyperpod-inference-team-role \
  --policy-name eks-access \
  --policy-document file:///tmp/eks-access-policy.json
```

> **注意**：这是最小权限。如果团队需要通过 HyperPod CLI 提交任务，还需额外添加 `sagemaker:DescribeCluster` 等权限。

### 4.2 绑定 IAM Role 到 EKS 团队 Group

```bash
# Training Role → Training 团队 Group
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:role/hyperpod-training-team-role \
  --kubernetes-groups '["hyperpod-ns-training-namespace-level-group"]' \
  --region us-east-2

# Inference Role → Inference 团队 Group
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:role/hyperpod-inference-team-role \
  --kubernetes-groups '["hyperpod-ns-inference-namespace-level-group"]' \
  --region us-east-2
```

### 4.3 添加已有 IAM 用户到团队

如果使用 IAM User（而非 Role），直接创建 Access Entry：

```bash
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:user/training-user-1 \
  --kubernetes-groups '["hyperpod-ns-training-namespace-level-group"]' \
  --region us-east-2
```

### 4.4 更新已有用户的团队归属

```bash
aws eks update-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:user/existing-user \
  --kubernetes-groups '["hyperpod-ns-training-namespace-level-group"]' \
  --region us-east-2
```

> **注意**: `--kubernetes-groups` 是**完整替换**，不是追加。如果用户需要同时属于多个团队，需同时列出所有 group：
> ```bash
> --kubernetes-groups '["hyperpod-ns-training-namespace-level-group","hyperpod-ns-inference-namespace-level-group"]'
> ```

### 4.5 团队成员连接集群

团队成员 assume role 后生成 kubeconfig：

```bash
# 方式一：直接使用 role ARN 生成 kubeconfig（推荐）
aws eks update-kubeconfig \
  --name eks-cluster-hypd-ohio-0225 \
  --region us-east-2 \
  --role-arn arn:aws:iam::<account-id>:role/hyperpod-training-team-role

# 方式二：先 assume role，再生成 kubeconfig
CREDS=$(aws sts assume-role \
  --role-arn arn:aws:iam::<account-id>:role/hyperpod-training-team-role \
  --role-session-name my-session)
export AWS_ACCESS_KEY_ID=$(echo $CREDS | python3 -c "import sys,json; print(json.load(sys.stdin)['Credentials']['AccessKeyId'])")
export AWS_SECRET_ACCESS_KEY=$(echo $CREDS | python3 -c "import sys,json; print(json.load(sys.stdin)['Credentials']['SecretAccessKey'])")
export AWS_SESSION_TOKEN=$(echo $CREDS | python3 -c "import sys,json; print(json.load(sys.stdin)['Credentials']['SessionToken'])")
aws eks update-kubeconfig --name eks-cluster-hypd-ohio-0225 --region us-east-2
```

---

## 5. 验证 RBAC 配置

### 5.1 方式一：kubectl auth can-i（管理员快速验证）

无需真实 IAM 身份，模拟用户权限检查：

```bash
# Training 用户在 Training namespace 创建 PyTorchJob → 预期: yes
kubectl auth can-i create pytorchjobs \
  --as=training-user \
  --as-group=hyperpod-ns-training-namespace-level-group \
  -n hyperpod-ns-training

# Training 用户在 Inference namespace 创建 PyTorchJob → 预期: no
kubectl auth can-i create pytorchjobs \
  --as=training-user \
  --as-group=hyperpod-ns-training-namespace-level-group \
  -n hyperpod-ns-inference

# Training 用户查看自己的 ClusterQueue → 预期: yes
kubectl auth can-i get clusterqueues/hyperpod-ns-training-clusterqueue \
  --as=training-user \
  --as-group=hyperpod-ns-training-namespace-level-group

# Training 用户查看 Inference 的 ClusterQueue → 预期: no
kubectl auth can-i get clusterqueues/hyperpod-ns-inference-clusterqueue \
  --as=training-user \
  --as-group=hyperpod-ns-training-namespace-level-group
```

### 5.2 方式二：用真实 IAM Role 实际测试（推荐）

使用第 4 节创建的团队 IAM Role，assume role 后执行实际操作：

```bash
# ── 以 Training 团队身份测试 ──
CREDS=$(aws sts assume-role \
  --role-arn arn:aws:iam::<account-id>:role/hyperpod-training-team-role \
  --role-session-name rbac-test-training --output json)
export AWS_ACCESS_KEY_ID=$(echo $CREDS | python3 -c "import sys,json; print(json.load(sys.stdin)['Credentials']['AccessKeyId'])")
export AWS_SECRET_ACCESS_KEY=$(echo $CREDS | python3 -c "import sys,json; print(json.load(sys.stdin)['Credentials']['SecretAccessKey'])")
export AWS_SESSION_TOKEN=$(echo $CREDS | python3 -c "import sys,json; print(json.load(sys.stdin)['Credentials']['SessionToken'])")
aws eks update-kubeconfig --name eks-cluster-hypd-ohio-0225 --region us-east-2 --kubeconfig /tmp/training-kubeconfig

# 查看 Training namespace pods → 预期: 成功
kubectl --kubeconfig /tmp/training-kubeconfig get pods -n hyperpod-ns-training

# 查看 Inference namespace pods → 预期: Forbidden
kubectl --kubeconfig /tmp/training-kubeconfig get pods -n hyperpod-ns-inference

# 查看 Training ClusterQueue → 预期: 成功
kubectl --kubeconfig /tmp/training-kubeconfig get clusterqueue hyperpod-ns-training-clusterqueue

# 查看 Inference ClusterQueue → 预期: Forbidden
kubectl --kubeconfig /tmp/training-kubeconfig get clusterqueue hyperpod-ns-inference-clusterqueue

# 在 Training namespace 创建 ConfigMap → 预期: 成功
kubectl --kubeconfig /tmp/training-kubeconfig create configmap rbac-test --from-literal=test=true -n hyperpod-ns-training

# 在 Inference namespace 创建 ConfigMap → 预期: Forbidden
kubectl --kubeconfig /tmp/training-kubeconfig create configmap rbac-test --from-literal=test=true -n hyperpod-ns-inference

# 查看 WorkloadPriorityClasses → 预期: 成功（所有团队共享的集群资源）
kubectl --kubeconfig /tmp/training-kubeconfig get workloadpriorityclasses

# 提交 PyTorchJob dry-run → 预期: 成功
kubectl --kubeconfig /tmp/training-kubeconfig apply --dry-run=server \
  -f demo-jobs/01-training-team-train-job.yaml

# 清理
kubectl --kubeconfig /tmp/training-kubeconfig delete configmap rbac-test -n hyperpod-ns-training
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
```

### 5.3 实测结果（2026-04-13 验证通过）

使用 `hyperpod-training-team-role` 和 `hyperpod-inference-team-role` 实际测试结果：

| 测试操作 | Training Role | Inference Role |
|----------|:---:|:---:|
| 查看自己 namespace 的 pods | **yes** | **yes** |
| 查看自己的 ClusterQueue | **yes** | **yes** |
| 查看对方 namespace 的 pods | **Forbidden** | **Forbidden** |
| 查看对方 ClusterQueue | **Forbidden** | **Forbidden** |
| 在自己 namespace 创建 ConfigMap | **yes** | **yes** |
| 在对方 namespace 创建 ConfigMap | **Forbidden** | **Forbidden** |
| 提交自己团队的 PyTorchJob (dry-run) | **yes** | **yes** |
| 提交对方团队的 PyTorchJob (dry-run) | **Forbidden** | **Forbidden** |
| 查看 WorkloadPriorityClasses | **yes** | **yes** |
| 查看 ResourceFlavors | **yes** | **yes** |

> 所有跨团队操作均被正确拒绝，四层隔离机制全部生效。

---

## 6. 团队用户操作指南

配置完成后，团队成员使用以下方式操作：

### 6.1 配置 kubeconfig

```bash
aws eks update-kubeconfig \
  --name eks-cluster-hypd-ohio-0225 \
  --region us-east-2
```

### 6.2 提交任务

Training 团队成员提交任务时，必须指定自己的 namespace 和 queue：

```yaml
metadata:
  namespace: hyperpod-ns-training                              # 自己的 namespace
  labels:
    kueue.x-k8s.io/queue-name: hyperpod-ns-training-localqueue  # 自己的队列
    kueue.x-k8s.io/priority-class: training-priority             # 选择优先级
```

### 6.3 查看任务状态

```bash
# 查看自己团队的 workloads
kubectl get workloads -n hyperpod-ns-training

# 查看自己团队的 pods
kubectl get pods -n hyperpod-ns-training

# 查看自己团队的 ClusterQueue 使用情况
kubectl get clusterqueue hyperpod-ns-training-clusterqueue
```

---

## 7. 完整隔离机制总览

| 层级 | 机制 | 防止什么 | 来源 |
|------|------|----------|------|
| **Kueue** | LocalQueue namespace 隔离 | 跨 namespace 引用别的团队队列 | Policy 创建时自动生成 |
| **Kueue** | ClusterQueue namespaceSelector | 跨 namespace 的 workload 不被接纳 | Policy 创建时自动生成 |
| **Kueue** | ValidatingAdmissionPolicy | 任务必须携带 queue-name label | Addon 安装时自动生成 |
| **K8s** | RBAC Role + RoleBinding | 用户只能在自己的 namespace 操作 | **本文档配置** |
| **EKS** | Access Entry + Group | IAM 身份映射到 K8s Group | **本文档配置** |

---

## 8. 新增团队模板

新增团队时，替换以下模板中的 `<team>` 为团队名称：

```bash
# 1. 创建 Compute Quota（通过 SageMaker API 或 Console）
# 这会自动创建 namespace: hyperpod-ns-<team>, ClusterQueue, LocalQueue

# 2. 创建 RBAC
kubectl apply -f - <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: hyperpod-ns-<team>-cluster-role
rules:
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["list", "get"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["clusterqueues"]
    resourceNames: ["hyperpod-ns-<team>-clusterqueue"]
    verbs: ["list", "get", "watch"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["resourceflavors", "workloadpriorityclasses"]
    verbs: ["list", "get", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: hyperpod-ns-<team>-cluster-role-binding
subjects:
  - kind: Group
    name: hyperpod-ns-<team>-namespace-level-group
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: hyperpod-ns-<team>-cluster-role
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: hyperpod-ns-<team>
  name: hyperpod-ns-<team>-namespace-role
rules:
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["get", "describe"]
  - apiGroups: ["batch"]
    resources: ["jobs"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["create", "get", "watch", "list"]
  - apiGroups: [""]
    resources: ["nodes", "nodes/status", "pods/status"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["pods/log"]
    verbs: ["get", "list"]
  - apiGroups: ["kubeflow.org"]
    resources: ["pytorchjobs", "pytorchjobs/status"]
    verbs: ["get", "list", "watch", "create", "delete", "update"]
  - apiGroups: [""]
    resources: ["serviceaccounts"]
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["create", "update", "get", "delete"]
  - apiGroups: [""]
    resources: ["secrets"]
    verbs: ["create", "get", "list", "delete"]
  - apiGroups: ["apiextensions.k8s.io"]
    resources: ["customresourcedefinitions"]
    verbs: ["list", "get"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["workloads", "workloads/status"]
    verbs: ["get", "list", "watch", "patch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  namespace: hyperpod-ns-<team>
  name: hyperpod-ns-<team>-namespace-role-binding
subjects:
  - kind: Group
    name: hyperpod-ns-<team>-namespace-level-group
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: Role
  name: hyperpod-ns-<team>-namespace-role
  apiGroup: rbac.authorization.k8s.io
EOF

# 3. 创建团队 IAM Role
aws iam create-role \
  --role-name hyperpod-<team>-team-role \
  --assume-role-policy-document file:///tmp/team-role-trust-policy.json \
  --description "HyperPod <team> team"

aws iam put-role-policy \
  --role-name hyperpod-<team>-team-role \
  --policy-name eks-access \
  --policy-document file:///tmp/eks-access-policy.json

# 4. 绑定到 EKS 团队 Group
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:role/hyperpod-<team>-team-role \
  --kubernetes-groups '["hyperpod-ns-<team>-namespace-level-group"]' \
  --region us-east-2
```

---

## 9. 清理

```bash
# 删除 EKS Access Entry
aws eks delete-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:role/hyperpod-training-team-role \
  --region us-east-2
aws eks delete-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::<account-id>:role/hyperpod-inference-team-role \
  --region us-east-2

# 删除 IAM Role 内联策略和 Role
aws iam delete-role-policy --role-name hyperpod-training-team-role --policy-name eks-access
aws iam delete-role --role-name hyperpod-training-team-role
aws iam delete-role-policy --role-name hyperpod-inference-team-role --policy-name eks-access
aws iam delete-role --role-name hyperpod-inference-team-role

# 删除 K8s RBAC 资源
kubectl delete clusterrole hyperpod-ns-training-cluster-role hyperpod-ns-inference-cluster-role
kubectl delete clusterrolebinding hyperpod-ns-training-cluster-role-binding hyperpod-ns-inference-cluster-role-binding
kubectl delete role hyperpod-ns-training-namespace-role -n hyperpod-ns-training
kubectl delete role hyperpod-ns-inference-namespace-role -n hyperpod-ns-inference
kubectl delete rolebinding hyperpod-ns-training-namespace-role-binding -n hyperpod-ns-training
kubectl delete rolebinding hyperpod-ns-inference-namespace-role-binding -n hyperpod-ns-inference
```
