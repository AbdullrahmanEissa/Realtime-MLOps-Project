# Churn Model MLOps Demo

A simple demonstration of MLOps practices for a customer churn prediction model deployed on Amazon EKS with KServe and ArgoCD.

## What Does This Model Do?

**Real-World Example:**

Imagine you run a telecom company with thousands of customers. Some customers are happy and stay for years, while others leave (churn) after a few months. This model predicts which customers are likely to leave.

**Example Customer:**
- **Sarah** is 45 years old
- Been a customer for 24 months
- Pays \$79.99/month
- Total spent: \$1,920
- Called customer support 3 times this month

**Model Prediction:**
```json
{
  "churn": 1,
  "churn_probability": 0.73
}
```

**Translation:** Sarah has a **73% chance of canceling her subscription**. Why? She is calling support frequently (unhappy) and paying relatively high fees. Your business can now:
- Offer her a discount
- Reach out with personalized support
- Prevent losing her before she leaves

**The model looks at patterns** like:
- High monthly charges -> More likely to churn
- More support calls -> Customer is frustrated
- Low tenure -> Haven't built loyalty yet

This helps businesses **save customers proactively** instead of reacting after they've already left!

## Project Structure

```text
churn-model/
├── generate_data.py          # Generate synthetic churn dataset
├── train.py                   # Train the model
├── api.py                     # FastAPI inference server
├── index.html                 # Web interface for predictions
├── requirements.txt           # Python dependencies
├── Dockerfile                 # Container image
├── .dvc/config               # DVC configuration
├── models/
│   └── churn_model.pkl.dvc   # DVC metadata for model
├── k8s/
│   ├── serviceaccount.yaml   # Namespace, ServiceAccount, and S3 secret
│   └── inference.yaml        # KServe InferenceService manifest
├── .github/workflows/
│   └── mlops-pipeline.yaml   # GitHub Actions CI/CD
└── argocd/
    └── application.yaml      # ArgoCD Application manifest
```

## MLOps Pipeline Steps

### 1. Initial Setup

```bash
# Install dependencies
pip install -r requirements.txt

# Generate dataset
python generate_data.py

# Train model
python train.py

# Test API locally
python api.py
# Visit http://localhost:8000 for the Web UI or http://localhost:8000/docs for Swagger docs
```

### 2. DVC Setup & Push Model to S3

```bash
# Configure AWS credentials (if not already done)
export AWS_ACCESS_KEY_ID=your-key
export AWS_SECRET_ACCESS_KEY=your-secret
export AWS_DEFAULT_REGION=eu-north-1

# Create S3 bucket in eu-north-1
aws s3 mb s3://my-bucket --region eu-north-1

# Initialize DVC and configure S3 remote
dvc init
dvc remote add -d myremote s3://my-bucket/churn-model

# Track model with DVC and push to S3
dvc add models/churn_model.pkl
dvc push

# Verify model is in S3
aws s3 ls s3://my-bucket/churn-model/models/ --recursive

# Commit DVC metadata
git add models/churn_model.pkl.dvc .dvc/ .gitignore
git commit -m "Track model with DVC"
```

### 3. Amazon EKS Cluster Setup (`eu-north-1`)

Create an EKS cluster with managed worker nodes using `eksctl`:

```bash
# Create EKS cluster in eu-north-1 (Free Tier eligible nodes, unmanaged nodegroup)
eksctl create cluster \
  --name churn-model-cluster \
  --region eu-north-1 \
  --version 1.32 \
  --zones eu-north-1a,eu-north-1b \
  --nodegroup-name flex-workers \
  --node-type m7i-flex.large \
  --nodes 2 \
  --nodes-min 1 \
  --nodes-max 2 \
  --managed=false

# Update local kubeconfig
aws eks update-kubeconfig --region eu-north-1 --name churn-model-cluster

```

### 4. Build & Push Docker Image to Amazon ECR (`eu-north-1`)

```bash
AWS_ACCOUNT_ID=\$(aws sts get-caller-identity --query Account --output text)
AWS_REGION=eu-north-1
REPO_NAME=churn-predictor
ECR_REGISTRY="\({AWS_ACCOUNT_ID}.dkr.ecr.\){AWS_REGION}.amazonaws.com"
IMAGE_URI="\({ECR_REGISTRY}/\){REPO_NAME}:latest"

# 1. Create ECR Repository (if it does not exist)
aws ecr create-repository --repository-name "\(REPO_NAME" --region "\)AWS_REGION" 2>/dev/null || true

# 2. Authenticate Docker with Amazon ECR
aws ecr get-login-password --region "\$AWS_REGION" | docker login --username AWS --password-stdin "\$ECR_REGISTRY"

# 3. Build Docker image locally
docker build -t "\$REPO_NAME:latest" .

# 4. Tag and push image to ECR
docker tag "\(REPO_NAME:latest" "\)IMAGE_URI"
docker push "\$IMAGE_URI"

echo "Pushed Image URI: \$IMAGE_URI"
```

### 5. KServe Setup on EKS

Install the KServe dependencies (Cert-Manager) and KServe CRDs:

```bash
# Install Cert-Manager via Helm (required for KServe webhooks)
helm install cert-manager oci://quay.io/jetstack/charts/cert-manager \
  --version v1.16.2 \
  --namespace cert-manager \
  --create-namespace \
  --set crds.enabled=true

kubectl wait --for=condition=Available --timeout=300s deployment/cert-manager-webhook -n cert-manager

# Install KServe CRDs & Controller via Helm (RawDeployment mode)
helm install kserve-crd oci://ghcr.io/kserve/charts/kserve-crd \
  --version v0.16.0 \
  --namespace kserve \
  --create-namespace

helm install kserve oci://ghcr.io/kserve/charts/kserve \
  --version v0.16.0 \
  --namespace kserve \
  --set kserve.controller.deploymentMode=RawDeployment

kubectl wait --for=condition=Available --timeout=300s deployment/kserve-controller-manager -n kserve

# Create namespace, ServiceAccount and S3 secret for KServe
# Update k8s/serviceaccount.yaml with your AWS credentials and eu-north-1 region first
kubectl apply -f k8s/serviceaccount.yaml

# Deploy InferenceService
kubectl apply -f k8s/inference.yaml

# Wait for InferenceService to be ready
kubectl get inferenceservice churn-predictor -n churn-model -w

```

### 6. Test KServe Inference on EKS

Once `READY` is `True`, get the external LoadBalancer URL assigned by EKS:

```bash
# Get the InferenceService external URL
SERVICE_URL=\$(kubectl get inferenceservice churn-predictor -n churn-model -o jsonpath='{.status.url}')
echo "KServe Endpoint: \$SERVICE_URL"

# Test prediction with curl
# Order: age, tenure_months, monthly_charges, total_charges, num_support_calls
curl -X POST "\${SERVICE_URL}/v1/models/churn-predictor:predict" \
  -H "Content-Type: application/json" \
  -d '{
    "instances": [
      [45, 24, 79.99, 1920.00, 3]
    ]
  }'
```

*(Note: If testing before DNS is configured or running in RawDeployment mode without an Ingress controller, you can still port-forward to test: `kubectl port-forward -n churn-model svc/churn-predictor-predictor 8000:80`.)*

Expected response:
```json
{
  "predictions": [1]
}
```

### 7. GitHub Actions CI/CD

**Required Repository Secrets:**
- `AWS_ACCESS_KEY_ID`
- `AWS_SECRET_ACCESS_KEY`

**Pipeline Flow:**
1. Checkout code from `CI/CD` branch
2. Generate dataset & train model
3. Push model artifact to S3 (`eu-north-1`) via DVC
4. Build Docker image & push to Amazon ECR (`eu-north-1`)
5. Update `k8s/inference.yaml` with the new ECR image tag
6. Commit changes back to Git (triggers ArgoCD sync)

### 8. ArgoCD (GitOps) on EKS

```bash
# Install ArgoCD (includes Application and ApplicationSet CRDs)
kubectl create namespace argocd
kubectl apply --server-side -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

# Wait for ArgoCD server to be ready
kubectl wait --for=condition=Available --timeout=300s deployment/argocd-server -n argocd

# Deploy ArgoCD Application
kubectl apply -f argocd/application.yaml

# Access ArgoCD UI locally via port-forward (or expose via LoadBalancer)
kubectl port-forward svc/argocd-server -n argocd 8080:443

# Get initial admin password
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d
```

## Complete MLOps Workflow

1. **Developer pushes code** -> GitHub (`CI/CD` branch)
2. **GitHub Actions triggered:**
   - Trains model
   - Pushes model to S3 (DVC)
   - Builds Docker image & pushes to ECR
   - Updates `k8s/inference.yaml`
3. **ArgoCD detects change** in `k8s/inference.yaml`
4. **ArgoCD syncs** -> Deploys updated manifest to Amazon EKS (`eu-north-1`)
5. **KServe serves** the new model version on EKS

## Local API Usage

You can use the HTML webpage at `http://localhost:8000`, or send a direct POST request using cURL:

```bash
curl -X POST http://localhost:8000/predict \
  -H "Content-Type: application/json" \
  -d '{
    "age": 45,
    "tenure_months": 24,
    "monthly_charges": 79.99,
    "total_charges": 1920.00,
    "num_support_calls": 3
  }'
```

Response:
```json
{
  "churn": 1,
  "churn_probability": 0.73
}
```

## Key Components

- **DVC**: Version control for data and models in S3
- **Amazon S3**: Remote storage for models and data (`eu-north-1`)
- **Amazon EKS**: Managed Kubernetes cluster for production workloads (`eu-north-1`)
- **KServe**: Serverless ML inference on Kubernetes
- **GitHub Actions**: CI/CD automation
- **ArgoCD**: GitOps continuous deployment

## Cleanup (Avoid Ongoing AWS Charges)

Delete the EKS cluster and verify that all CloudFormation stacks are removed:

```bash
# 1. Delete the EKS cluster and its nodegroup
eksctl delete cluster --name churn-model-cluster --region eu-north-1 --wait

# 2. Confirm no leftover CloudFormation stacks remain
aws cloudformation list-stacks \
  --region eu-north-1 \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE ROLLBACK_COMPLETE DELETE_IN_PROGRESS DELETE_FAILED \
  --query "StackSummaries[?contains(StackName, 'churn-model-cluster')].[StackName,StackStatus]" \
  --output table
```

## Notes

- Replace `<AWS_ACCOUNT_ID>.dkr.ecr.eu-north-1.amazonaws.com` in YAML files with your actual Amazon ECR registry URI
- Replace `your-org` in `argocd/application.yaml` with your GitHub username/organization
- Replace `my-bucket` with your S3 bucket name
