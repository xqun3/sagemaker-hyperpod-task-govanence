# HyperPod Task Governance — 团队 RBAC 完整配置指南

> 基于实际操作验证（2026-04-16），包含完整命令和测试结果。

## 环境信息

| 项目 | 值 |
|------|-----|
| AWS Account | `596899493901` |
| Region | `us-east-2` |
| HyperPod 集群 | `hp-cluster-hypd-ohio-0225` |
| EKS 集群 | `eks-cluster-hypd-ohio-0225` |
| Training namespace | `hyperpod-ns-training` |
| Inference namespace | `hyperpod-ns-inference` |

### 团队与用户分配

| 用户 | 团队 | Namespace | K8s Group |
|------|------|-----------|-----------|
| lisi | Training | hyperpod-ns-training | hyperpod-ns-training-namespace-level-group |
| wanger | Training | hyperpod-ns-training | hyperpod-ns-training-namespace-level-group |
| zhangsan | Inference | hyperpod-ns-inference | hyperpod-ns-inference-namespace-level-group |

### 前提条件

- [x] HyperPod Task Governance Add-on 已安装
- [x] Compute Quota 已创建（Training + Inference 团队），namespace 已自动生成
- [x] 有 EKS 集群管理员权限

---

## 完整流程概览

```
Step 1: 创建 K8s RBAC 资源         ← 定义团队在 K8s 中的权限边界
    ↓
Step 2: 创建 IAM User              ← 为每个团队成员创建 IAM 身份
    ↓
Step 3: 给 IAM User 添加 EKS 权限   ← 让用户能连接 EKS 集群
    ↓
Step 4: 绑定 IAM User 到团队 Group  ← 通过 EKS Access Entry 映射到 K8s RBAC
    ↓
Step 5: 验证权限隔离               ← 确认跨团队操作被拒绝
```

---

## Step 1: 创建 K8s RBAC 资源

每个团队需要 4 个 RBAC 资源：

```
┌─────────────────────────────────────────────────────────────────┐
│  Cluster-scoped (集群级别)                                       │
│                                                                  │
│  ClusterRole         → 只读: namespace / 自己的 CQ / Flavors    │
│  ClusterRoleBinding  → 绑定到团队 Group                          │
├─────────────────────────────────────────────────────────────────┤
│  Namespace-scoped (hyperpod-ns-<team>)                          │
│                                                                  │
│  Role                → CRUD: PyTorchJob/Job/Pod/Workload/...    │
│  RoleBinding         → 绑定到团队 Group                          │
└─────────────────────────────────────────────────────────────────┘
```

### 方式一：Helm Chart（推荐）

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

### 方式二：kubectl apply

#### Training 团队 RBAC

```bash
kubectl apply -f - <<'EOF'
# ── ClusterRole: 集群级别只读 ──
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: hyperpod-ns-training-cluster-role
rules:
  - apiGroups: [""]
    resources: ["namespaces"]
    verbs: ["list", "get"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["clusterqueues"]
    resourceNames: ["hyperpod-ns-training-clusterqueue"]
    verbs: ["list", "get", "watch"]
  - apiGroups: ["kueue.x-k8s.io"]
    resources: ["resourceflavors", "workloadpriorityclasses"]
    verbs: ["list", "get", "watch"]
---
# ── ClusterRoleBinding ──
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
# ── Role: namespace 级别 CRUD ──
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: hyperpod-ns-training
  name: hyperpod-ns-training-namespace-role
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
# ── RoleBinding ──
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

#### Inference 团队 RBAC

```bash
kubectl apply -f - <<'EOF'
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

#### 验证 RBAC 资源创建成功

```bash
kubectl get clusterrole,clusterrolebinding,role,rolebinding -A | grep hyperpod-ns
```

---

## Step 2: 创建 IAM User

为每个团队成员创建 IAM User：

```bash
# 创建用户
aws iam create-user --user-name lisi
aws iam create-user --user-name wanger
aws iam create-user --user-name zhangsan
```

> **实际执行结果**:
> ```
> arn:aws:iam::596899493901:user/lisi
> arn:aws:iam::596899493901:user/wanger
> arn:aws:iam::596899493901:user/zhangsan
> ```

---

## Step 3: 给 IAM User 添加 EKS 访问权限

IAM User 需要 `eks:DescribeCluster` 和 `eks:AccessKubernetesApi` 才能连接 EKS 集群。

### 方式一：创建共享 IAM Policy（推荐）

```bash
# 创建 Policy
aws iam create-policy \
  --policy-name HyperPodEKSAccess \
  --policy-document '{
    "Version": "2012-10-17",
    "Statement": [{
      "Effect": "Allow",
      "Action": [
        "eks:DescribeCluster",
        "eks:AccessKubernetesApi"
      ],
      "Resource": "arn:aws:eks:us-east-2:596899493901:cluster/eks-cluster-hypd-ohio-0225"
    }]
  }'

# 附加到每个用户
POLICY_ARN="arn:aws:iam::596899493901:policy/HyperPodEKSAccess"
aws iam attach-user-policy --user-name lisi     --policy-arn $POLICY_ARN
aws iam attach-user-policy --user-name wanger   --policy-arn $POLICY_ARN
aws iam attach-user-policy --user-name zhangsan --policy-arn $POLICY_ARN
```

### 方式二：内联 Policy（快速测试）

```bash
for user in lisi wanger zhangsan; do
  aws iam put-user-policy --user-name $user --policy-name eks-access \
    --policy-document '{
      "Version": "2012-10-17",
      "Statement": [{
        "Effect": "Allow",
        "Action": ["eks:DescribeCluster", "eks:AccessKubernetesApi"],
        "Resource": "arn:aws:eks:us-east-2:596899493901:cluster/eks-cluster-hypd-ohio-0225"
      }]
    }'
done
```

---

## Step 4: 绑定 IAM User 到团队 Group

通过 EKS Access Entry 将 IAM User 映射到 Kubernetes Group：

```bash
# lisi → Training 团队
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::596899493901:user/lisi \
  --kubernetes-groups '["hyperpod-ns-training-namespace-level-group"]' \
  --region us-east-2

# wanger → Training 团队
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::596899493901:user/wanger \
  --kubernetes-groups '["hyperpod-ns-training-namespace-level-group"]' \
  --region us-east-2

# zhangsan → Inference 团队
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::596899493901:user/zhangsan \
  --kubernetes-groups '["hyperpod-ns-inference-namespace-level-group"]' \
  --region us-east-2
```

> **实际执行结果**:
> ```json
> {"principalArn": "arn:aws:iam::596899493901:user/lisi",     "kubernetesGroups": ["hyperpod-ns-training-namespace-level-group"]}
> {"principalArn": "arn:aws:iam::596899493901:user/wanger",   "kubernetesGroups": ["hyperpod-ns-training-namespace-level-group"]}
> {"principalArn": "arn:aws:iam::596899493901:user/zhangsan", "kubernetesGroups": ["hyperpod-ns-inference-namespace-level-group"]}
> ```

### 注意事项

- `--kubernetes-groups` 是**完整替换**，不是追加
- 如果用户需要同时属于多个团队：
  ```bash
  --kubernetes-groups '["hyperpod-ns-training-namespace-level-group","hyperpod-ns-inference-namespace-level-group"]'
  ```
- 修改已有绑定用 `update-access-entry`（不是 create）

---

## Step 5: 验证权限隔离

### 5.1 管理员快速验证（kubectl auth can-i）

```bash
# ── lisi (Training) ──
echo "=== lisi 在 Training namespace ==="
kubectl auth can-i create pytorchjobs \
  --as=lisi --as-group=hyperpod-ns-training-namespace-level-group \
  -n hyperpod-ns-training    # → yes

echo "=== lisi 在 Inference namespace ==="
kubectl auth can-i create pytorchjobs \
  --as=lisi --as-group=hyperpod-ns-training-namespace-level-group \
  -n hyperpod-ns-inference   # → no

# ── zhangsan (Inference) ──
echo "=== zhangsan 在 Inference namespace ==="
kubectl auth can-i create pytorchjobs \
  --as=zhangsan --as-group=hyperpod-ns-inference-namespace-level-group \
  -n hyperpod-ns-inference   # → yes

echo "=== zhangsan 在 Training namespace ==="
kubectl auth can-i create pytorchjobs \
  --as=zhangsan --as-group=hyperpod-ns-inference-namespace-level-group \
  -n hyperpod-ns-training    # → no
```

### 5.2 实测结果（2026-04-16 验证通过）

| 测试操作 | lisi (Training) | wanger (Training) | zhangsan (Inference) |
|----------|:---:|:---:|:---:|
| 自己 namespace: 创建 PyTorchJob | **yes** | **yes** | **yes** |
| 自己 namespace: 查看 Pods | **yes** | **yes** | **yes** |
| 对方 namespace: 创建 PyTorchJob | **Forbidden** | **Forbidden** | **Forbidden** |
| 对方 namespace: 查看 Pods | **Forbidden** | **Forbidden** | **Forbidden** |
| 查看自己的 ClusterQueue | **yes** | **yes** | **yes** |
| 查看对方的 ClusterQueue | **Forbidden** | **Forbidden** | **Forbidden** |

---

## 团队成员使用指南

配置完成后，团队成员按以下步骤操作：

### 1. 配置 AWS CLI 凭证

```bash
aws configure
# 输入 Access Key ID / Secret Access Key / Region: us-east-2
```

### 2. 连接 EKS 集群

```bash
aws eks update-kubeconfig \
  --name eks-cluster-hypd-ohio-0225 \
  --region us-east-2
```

### 3. 提交任务

```yaml
# my-training-job.yaml
apiVersion: kubeflow.org/v1
kind: PyTorchJob
metadata:
  name: my-training-job
  namespace: hyperpod-ns-training                             # ← 自己的 namespace
  labels:
    kueue.x-k8s.io/queue-name: hyperpod-ns-training-localqueue  # ← 自己的队列
    kueue.x-k8s.io/priority-class: training-priority             # ← 选择优先级
spec:
  pytorchReplicaSpecs:
    Master:
      replicas: 1
      template:
        metadata:
          labels:
            kueue.x-k8s.io/queue-name: hyperpod-ns-training-localqueue
        spec:
          containers:
          - name: pytorch
            image: my-training-image:latest
            ...
```

```bash
kubectl apply -f my-training-job.yaml
```

### 4. 查看任务状态

```bash
kubectl get workloads -n hyperpod-ns-training
kubectl get pytorchjob -n hyperpod-ns-training
kubectl get pods -n hyperpod-ns-training
kubectl get clusterqueue hyperpod-ns-training-clusterqueue
```

---

## 五层隔离机制总览

| 层级 | 机制 | 防止什么 | 配置方式 |
|------|------|----------|----------|
| 第 1 层 | LocalQueue Namespace 隔离 | 跨 namespace 引用其他团队队列 | Compute Quota 创建时自动生成 |
| 第 2 层 | ClusterQueue namespaceSelector | 跨 namespace 的 workload 不被接纳 | Compute Quota 创建时自动生成 |
| 第 3 层 | ValidatingAdmissionPolicy | 未携带 queue-name label 的任务被拒绝 | Add-on 安装时自动生成 |
| **第 4 层** | **K8s RBAC** | **用户只能在自己的 namespace 操作** | **本文档 Step 1** |
| **第 5 层** | **EKS Access Entry** | **IAM 身份映射到 K8s Group** | **本文档 Step 4** |

---

## 新增团队快速模板

新增一个团队只需替换 `<team>` 和 `<user>`：

```bash
# ── 1. 创建 Compute Quota (SageMaker Console/API) ──
# 自动生成: namespace, ClusterQueue, LocalQueue

# ── 2. 创建 RBAC (替换 <team>) ──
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

# ── 3. 创建 IAM User ──
aws iam create-user --user-name <user>

# ── 4. 添加 EKS 权限 ──
aws iam attach-user-policy --user-name <user> \
  --policy-arn arn:aws:iam::596899493901:policy/HyperPodEKSAccess

# ── 5. 绑定到团队 Group ──
aws eks create-access-entry \
  --cluster-name eks-cluster-hypd-ohio-0225 \
  --principal-arn arn:aws:iam::596899493901:user/<user> \
  --kubernetes-groups '["hyperpod-ns-<team>-namespace-level-group"]' \
  --region us-east-2

# ── 6. 验证 ──
kubectl auth can-i create pytorchjobs \
  --as=<user> --as-group=hyperpod-ns-<team>-namespace-level-group \
  -n hyperpod-ns-<team>
# → yes
```

---

## 清理

```bash
# ── 删除 EKS Access Entry ──
for user in lisi wanger zhangsan; do
  aws eks delete-access-entry \
    --cluster-name eks-cluster-hypd-ohio-0225 \
    --principal-arn arn:aws:iam::596899493901:user/$user \
    --region us-east-2
done

# ── 删除 IAM User 的 Policy 和 User ──
POLICY_ARN="arn:aws:iam::596899493901:policy/HyperPodEKSAccess"
for user in lisi wanger zhangsan; do
  aws iam detach-user-policy --user-name $user --policy-arn $POLICY_ARN 2>/dev/null
  aws iam delete-user-policy --user-name $user --policy-name eks-access 2>/dev/null
  aws iam delete-user --user-name $user
done
aws iam delete-policy --policy-arn $POLICY_ARN 2>/dev/null

# ── 删除 K8s RBAC ──
kubectl delete clusterrole hyperpod-ns-training-cluster-role hyperpod-ns-inference-cluster-role
kubectl delete clusterrolebinding hyperpod-ns-training-cluster-role-binding hyperpod-ns-inference-cluster-role-binding
kubectl delete role hyperpod-ns-training-namespace-role -n hyperpod-ns-training
kubectl delete role hyperpod-ns-inference-namespace-role -n hyperpod-ns-inference
kubectl delete rolebinding hyperpod-ns-training-namespace-role-binding -n hyperpod-ns-training
kubectl delete rolebinding hyperpod-ns-inference-namespace-role-binding -n hyperpod-ns-inference
```
