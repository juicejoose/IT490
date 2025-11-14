<?php
declare(strict_types=1);
error_reporting(E_ALL & ~E_DEPRECATED & ~E_USER_DEPRECATED);
require_once __DIR__ . '/../vendor/autoload.php';
require_once __DIR__ . '/validation.php';
require_once __DIR__ . '/rabbitmq_to_db.php';

use PhpAmqpLib\Connection\AMQPStreamConnection;
use PhpAmqpLib\Message\AMQPMessage;

$rabbitHosts = ['100.111.184.25', '100.88.178.106', '100.65.92.116', '100.83.8.45', '100.66.193.61'];
$port = 5672;
$username = 'backend2';
$password = 'password';
$vhost = '/app';

$connected = false;
$hostIndex = 0;
$retryCount = 5;

while (!$connected && $retryCount > 0) {
    $host = $rabbitHosts[$hostIndex];
    echo "[Backend2] Trying RabbitMQ host: {$host}\n";
    try {
        $connection = new AMQPStreamConnection($host, $port, $username, $password, $vhost);
        $channel = $connection->channel();
        $connected = true;
        echo "[Backend2] Connected to {$host}\n";
    } catch (Exception $e) {
        echo "[Backend2] Connection failed: {$e->getMessage()}\n";
        $hostIndex = ($hostIndex + 1) % count($rabbitHosts);
        $retryCount--;
        sleep(2);
    }
}
if (!$connected) {
    echo "[Backend2] Could not connect to any RabbitMQ host. Exiting.\n";
    exit(1);
}

// 1) Handle backend1_to_backend2 messages (DB tasks)
$callbackB1ToB2 = function ($msg) use ($channel) {
    $body = $msg->body ?? '{}';
    $data = json_decode($body, true) ?: [];

    echo "[Backend2] ← backend1_to_backend2 (DB task): " . json_encode($data) . "\n";

    // Forward to database queue (database service consumes db_request_queue)
    try {
        dbms_send_to_db($data);
        echo "[Backend2] → forwarded to db_request_queue via dbms_send_to_db()\n";
    } catch (Throwable $e) {
        echo "[Backend2] Error forwarding to DB: " . $e->getMessage() . "\n";
    }
    $channel->basic_ack($msg->delivery_info['delivery_tag']);
};

// 2) Handle db_response_queue messages — forward responses to frontend
$callbackDBResp = function ($msg) use ($channel) {
    $body = $msg->body ?? '{}';
    $data = json_decode($body, true) ?: [];

    echo "[Backend2] ← db_response_queue: " . json_encode($data) . "\n";

    // Forward to frontend output queue (backend1_to_frontend)
    $channel->basic_publish(new AMQPMessage(json_encode($data), ['content_type' => 'application/json']), '', 'backend1_to_frontend');
    echo "[Backend2] → forwarded DB response to backend1_to_frontend\n";

    $channel->basic_ack($msg->delivery_info['delivery_tag']);
};

// 3) Handle frontend_to_backend1 — backup frontend handling (validate + forward to backend1_to_backend2)
// Because we are in C1, both backends listen to frontend_to_backend1; backend2 acts as backup if needed
$callbackFrontend = function ($msg) use ($channel) {
    $body = $msg->body ?? '{}';
    $data = json_decode($body, true) ?: [];

    echo "[Backend2] ← frontend_to_backend1 (may be backup): " . json_encode($data) . "\n";

    // Validate using the shared validator (keep consistent with backend1)
    $validation = validateUserData($data['params'] ?? [], $data['action'] ?? '');
    if (!$validation['ok']) {
        $err = ['status' => 'error', 'message' => $validation['error']];
        $channel->basic_publish(new AMQPMessage(json_encode($err), ['content_type' => 'application/json']), '', 'backend1_to_frontend');
        $channel->basic_ack($msg->delivery_info['delivery_tag']);
        echo "[Backend2] Validation failed (backup): {$validation['error']}\n";
        return;
    }

    $data['params'] = $validation['data'];

    // As a backup frontend, publish to backend1_to_backend2 (DB handling)
    $channel->basic_publish(new AMQPMessage(json_encode($data), ['content_type' => 'application/json']), '', 'backend1_to_backend2');
    echo "[Backend2] → (backup) published to backend1_to_backend2: " . json_encode($data) . "\n";

    $channel->basic_ack($msg->delivery_info['delivery_tag']);
};

// Register consumers (mutual failover)
$channel->basic_consume('backend1_to_backend2', '', false, false, false, false, $callbackB1ToB2);
$channel->basic_consume('db_response_queue', '', false, false, false, false, $callbackDBResp);
$channel->basic_consume('frontend_to_backend1', '', false, false, false, false, $callbackFrontend);

echo "[Backend2] Consumers registered. Waiting for messages...\n";
while (count($channel->callbacks)) {
    $channel->wait();
}

$channel->close();
$connection->close();
