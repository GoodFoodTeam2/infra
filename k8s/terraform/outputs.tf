output "public_ip" {
  value = aws_eip.prod.public_ip
}

output "instance_id" {
  value = aws_instance.k8s.id
}

output "region" {
  value = var.region
}

output "k3s_version" {
  value = var.k3s_version
}
