output "public_ip" {
  value = aws_eip.k8s.public_ip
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

# Cible des tunnels SSH vers les NodePort (Headlamp)
output "private_ip" {
  value = aws_instance.k8s.private_ip
}
