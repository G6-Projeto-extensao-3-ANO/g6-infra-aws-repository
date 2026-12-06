#!/bin/bash
set -euo pipefail

export AWS_PAGER=""
export AWS_DEFAULT_REGION=us-east-1
P=g6   # prefixo das stacks

cd "$(dirname "$0")/infrastructure/cloudformation"

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/LabRole"

out() {
  aws cloudformation describe-stacks --stack-name "$1" \
    --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text
}

deploy() {
  local stack=$1 file=$2; shift 2
  echo ">>> Subindo $stack"
  if [ $# -gt 0 ]; then
    aws cloudformation deploy --stack-name "$stack" --template-file "$file" \
      --no-fail-on-empty-changeset --parameter-overrides "$@"
  else
    aws cloudformation deploy --stack-name "$stack" --template-file "$file" \
      --no-fail-on-empty-changeset
  fi
}

exists() { aws cloudformation describe-stacks --stack-name "$1" >/dev/null 2>&1; }

remove() {
  if exists "$1"; then
    echo ">>> Apagando $1"
    aws cloudformation delete-stack --stack-name "$1"
    aws cloudformation wait stack-delete-complete --stack-name "$1"
  fi
}

up() {
  deploy $P-vpc     01-vpc.yaml
  deploy $P-network 02-network.yaml
  deploy $P-s3      03-s3.yaml
  deploy $P-sns     04-message.yaml
  deploy $P-ssm     05-secrets.yaml

  RAW=$(out $P-s3 Bucket1Name)
  RESULTS=$(out $P-s3 Bucket2Name)
  TRUSTED=$(out $P-s3 Bucket3Name)
  for v in "$RAW" "$RESULTS" "$TRUSTED"; do
    [ -z "$v" ] || [ "$v" = "None" ] && { echo "ERRO: output de bucket vazio"; exit 1; }
  done

  deploy $P-catalog 06-catalog.yaml \
    DataBucketRaw="$RAW" DataBucketTrusted="$TRUSTED" AthenaResultsBucket="$RESULTS"

  deploy $P-api-gateway-s3 07-api-gateway-s3.yaml \
    BucketName="$RAW" ApiName=azure-aws-api StageName=hmg ApiGatewayRoleArn="$ROLE_ARN"

  echo "Infra básica pronta."
}

down() {
  # ordem inversa das dependências (inclui as stacks antigas/duplicadas)
  for s in data-viz-ec2 $P-api-gateway-s3 $P-catalog $P-ssm $P-secrets \
           $P-sns $P-message $P-bucket $P-s3 $P-network $P-vpc; do
    remove "$s"
  done

  # buckets com DeletionPolicy: Retain sobram depois que a stack é apagada
  for b in g6-03-bucket-raw g6-03-bucket-trusted g6-03-bucket-client; do
    if aws s3api head-bucket --bucket "$b" 2>/dev/null; then
      echo ">>> Esvaziando e removendo bucket $b"
      aws s3 rb "s3://$b" --force
    fi
  done

  # segredo fica "agendado pra exclusão" e bloqueia recriar com o mesmo nome
  aws secretsmanager delete-secret --secret-id g6-projeto/application-secret \
    --force-delete-without-recovery >/dev/null 2>&1 || true

  echo "Tudo removido."
}

case "${1:-}" in
  up)   up ;;
  down) down ;;
  redo) down; up ;;
  *)    echo "uso: bash infra-lab.sh up | down | redo" ;;
esac