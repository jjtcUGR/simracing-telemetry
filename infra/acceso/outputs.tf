output "roles" {
  description = "ARN de cada rol (los workflows los construyen con el secreto AWS_ACCOUNT_ID)"
  value       = { for nombre, rol in aws_iam_role.ci : nombre => rol.arn }
}
