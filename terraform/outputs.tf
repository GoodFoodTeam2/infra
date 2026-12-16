output "public_ip" {
  value = aws_eip.server.public_ip
}

output "urls" {
  value = {
    front_web   = "http://${aws_eip.server.public_ip}"
    front_admin = "http://${aws_eip.server.public_ip}:8080"
    api_gateway = "http://${aws_eip.server.public_ip}:8000"
  }
}

output "instance_id" {
  value = aws_instance.server.id
}

output "region" {
  value = var.region
}
