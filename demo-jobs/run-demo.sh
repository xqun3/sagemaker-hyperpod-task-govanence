#!/bin/bash
# HyperPod 多团队分账 Demo 脚本
# 模拟 Training 和 Inference 两个团队提交任务，观察资源分配和借用

set -e

echo "============================================"
echo "  HyperPod 多团队资源分配 Demo"
echo "============================================"
echo ""
echo "集群节点 (p4d.24xlarge, 每个 8 GPU):"
kubectl get nodes -l node.kubernetes.io/instance-type=ml.p4d.24xlarge --no-headers | awk '{print "  " $1 " (" $2 ")"}'
echo ""
echo "团队配额:"
echo "  Training:  8 GPU (1 p4d), 可借用 8 GPU"
echo "  Inference: 8 GPU (1 p4d), 可借用 8 GPU"
echo "  未分配:    8 GPU (1 p4d，第三个节点)"
echo ""

# --- Step 1 ---
echo "============================================"
echo "  Step 1: Training 团队提交训练任务 (8 GPU)"
echo "  优先级: training-priority (70)"
echo "============================================"
kubectl apply -f 01-training-team-train-job.yaml
echo ""
sleep 5

echo "当前 Workload 状态:"
kubectl get workloads -A
echo ""
echo "ClusterQueue 使用情况:"
kubectl get clusterqueue
echo ""

read -p "按回车继续提交下一个任务..."

# --- Step 2 ---
echo ""
echo "============================================"
echo "  Step 2: Inference 团队提交推理任务 (8 GPU)"
echo "  优先级: inference-priority (100)"
echo "============================================"
kubectl apply -f 02-inference-team-serve-job.yaml
echo ""
sleep 5

echo "当前 Workload 状态:"
kubectl get workloads -A
echo ""
echo "ClusterQueue 使用情况 (两个团队各用自己配额):"
kubectl get clusterqueue
echo ""

read -p "按回车继续提交下一个任务 (将触发借用)..."

# --- Step 3 ---
echo ""
echo "============================================"
echo "  Step 3: Training 团队提交微调任务 (8 GPU)"
echo "  优先级: fine-tuning-priority (60)"
echo "  预期: 超出 Training 配额，需要借用资源"
echo "============================================"
kubectl apply -f 03-training-team-finetune-job.yaml
echo ""
sleep 5

echo "当前 Workload 状态:"
kubectl get workloads -A
echo ""
echo "ClusterQueue 使用情况 (注意 Training 的 borrowed 字段):"
kubectl get clusterqueue
echo ""
echo "Training ClusterQueue 详细使用:"
kubectl get clusterqueue hyperpod-ns-training-clusterqueue -o jsonpath='{range .status.flavorsUsage[*]}{.name}: GPU total={.resources[?(@.name=="nvidia.com/gpu")].total}, borrowed={.resources[?(@.name=="nvidia.com/gpu")].borrowed}{"\n"}{end}'
echo ""

read -p "按回车继续提交最后一个任务 (可能触发排队/抢占)..."

# --- Step 4 ---
echo ""
echo "============================================"
echo "  Step 4: Inference 团队提交实验任务 (8 GPU)"
echo "  优先级: experimentation-priority (80)"
echo "  预期: 3 个 p4d 都被占用，任务排队或抢占"
echo "============================================"
kubectl apply -f 04-inference-team-experiment-job.yaml
echo ""
sleep 5

echo "当前 Workload 状态 (注意 PENDING 任务):"
kubectl get workloads -A
echo ""
echo "ClusterQueue 使用情况:"
kubectl get clusterqueue
echo ""
echo "Pod 状态:"
kubectl get pods -A -l kueue.x-k8s.io/managed=true --no-headers 2>/dev/null || kubectl get pods -n hyperpod-ns-training && kubectl get pods -n hyperpod-ns-inference
echo ""

# --- Summary ---
echo "============================================"
echo "  资源分配总结"
echo "============================================"
echo ""
echo "Training ClusterQueue:"
kubectl get clusterqueue hyperpod-ns-training-clusterqueue -o jsonpath='{range .status.flavorsUsage[*]}{.name}: GPU total={.resources[?(@.name=="nvidia.com/gpu")].total}, borrowed={.resources[?(@.name=="nvidia.com/gpu")].borrowed}{"\n"}{end}'
echo ""
echo "Inference ClusterQueue:"
kubectl get clusterqueue hyperpod-ns-inference-clusterqueue -o jsonpath='{range .status.flavorsUsage[*]}{.name}: GPU total={.resources[?(@.name=="nvidia.com/gpu")].total}, borrowed={.resources[?(@.name=="nvidia.com/gpu")].borrowed}{"\n"}{end}'
echo ""
echo "所有 Workload:"
kubectl get workloads -A -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,ADMITTED:.status.conditions[?(@.type=="Admitted")].status,QUEUE:.spec.queueName,PRIORITY:.spec.priorityClassName'
echo ""

echo "============================================"
echo "  清理命令 (需要时手动执行):"
echo "  kubectl delete pytorchjob --all -n hyperpod-ns-training"
echo "  kubectl delete pytorchjob --all -n hyperpod-ns-inference"
echo "============================================"
