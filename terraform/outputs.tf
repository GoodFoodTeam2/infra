# Depuis la bascule vers k3s, l'IP fixe de prod appartient au nœud Kubernetes
# (k8s/terraform). Ce serveur Docker Compose, arrêté, n'a plus qu'une IP temporaire.
output "public_ip" {
  value = aws_instance.server.public_ip
}

output "urls" {
  value = {
    front_web   = "http://${aws_instance.server.public_ip}"
    front_admin = "http://${aws_instance.server.public_ip}:8080"
    api_gateway = "http://${aws_instance.server.public_ip}:8000"
  }
}

output "instance_id" {
  value = aws_instance.server.id
}

output "region" {
  value = var.region
}
