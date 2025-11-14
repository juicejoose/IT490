#!/usr/bin/env bash

echo "Starting RabbitMQ service..."
sudo systemctl start rabbitmq-server

echo "Enabling management plugin..."
sudo rabbitmq-plugins enable rabbitmq_management || true

echo "Creating vhost, user, and permissions..."
sudo rabbitmqctl add_vhost /app || true
sudo rabbitmqctl add_user svc svcpass || true
sudo rabbitmqctl set_permissions -p /app svc ".*" ".*" ".*" || true

# rabbitmqadmin is part of the management plugin (CLI tool).
if ! command -v rabbitmqadmin >/dev/null 2>&1; then
  echo "Downloading rabbitmqadmin CLI..."
  curl -s -o rabbitmqadmin http://localhost:15672/cli/rabbitmqadmin
  chmod +x rabbitmqadmin
  sudo mv rabbitmqadmin /usr/local/bin/
fi

for q in frontend_to_backend1 backend1_to_frontend backend1_to_backend2 backend2_to_backend1 db_request_queue db_response_queue; do
  rabbitmqadmin -u svc -p svcpass -V /app declare queue name="$q" durable=true || true
done

echo "6 queues declared (classic, durable)."