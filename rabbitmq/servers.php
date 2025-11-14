<?php
require_once __DIR__ . '/../vendor/autoload.php';

use PhpAmqpLib\Connection\AMQPStreamConnection;
use PhpAmqpLib\Exception\AMQPIOException;
use PhpAmqpLib\Exception\AMQPConnectionClosedException;

class RabbitServer
{
    private array $queues = [
        'frontend_to_backend1',
        'backend1_to_frontend',
        'backend1_to_backend2',
        'backend2_to_backend1',
        'db_request_queue',
        'db_response_queue'
    ];

    // Host IPs for quorum cluster
    private array $rabbitHosts = ['100.111.184.25', '100.88.178.106', '100.65.92.116', '100.83.8.45', '100.66.193.61'];
    private string $username;
    private string $password;
    private int $port = 5672;
    private string $vhost = '/app';
    private ?AMQPStreamConnection $connection = null;
    private $channel;

    public function __construct(string $service)
    {
        $this->username = $service;       // service user (e.g., backend1, frontend, database)
        $this->password = 'password';     
    }

    public function run()
    {
        $connected = false;
        $ipIndex = 0;
        $retryCount = 5;

        while (!$connected && $retryCount > 0) {
            $host = $this->rabbitHosts[$ipIndex];
            echo "[Server] Trying RabbitMQ IP: {$host}\n";

            try {
                $this->connection = new AMQPStreamConnection(
                    $host,
                    $this->port,
                    $this->username,
                    $this->password,
                    $this->vhost
                );
                $this->channel = $this->connection->channel();
                $connected = true;
                echo "[Server] Connected to RabbitMQ at {$host}\n";

                $this->declareQueues();

                // keep connection alive; check cluster and reconnect if needed
                echo "[Server] Queues declared. Server will keep the connection open to monitor cluster.\n";

                // Simple keepalive loop to detect connection problems and reconnect
                while (true) {
                    try {
                        // ping by passive declare (no changes) — read consumer/message counts
                        foreach ($this->queues as $q) {
                            // passive=true to avoid creating queues if they don't exist
                            $this->channel->queue_declare($q, true);
                        }
                        // sleep a bit and continue; on connection failure exceptions will be thrown
                        sleep(5);
                    } catch (AMQPIOException | AMQPConnectionClosedException $e) {
                        echo "[Server] Connection lost: {$e->getMessage()}\n";
                        break; // outer loop will try next host
                    } catch (Exception $e) {
                        echo "[Server] Warning: {$e->getMessage()}\n";
                        // keep looping; it's safe to continue
                        sleep(2);
                    }
                }
            } catch (AMQPIOException | AMQPConnectionClosedException $e) {
                echo "[Server] Connection Error: {$e->getMessage()}\n";
                $ipIndex = ($ipIndex + 1) % count($this->rabbitHosts);
                $retryCount--;
                sleep(2);
            } catch (Exception $e) {
                echo "[Server] General Error: {$e->getMessage()}\n";
                $ipIndex = ($ipIndex + 1) % count($this->rabbitHosts);
                $retryCount--;
                sleep(2);
            }
        }

        if (!$connected) {
            echo "[Server] Could not connect to RabbitMQ after attempts. Exiting...\n";
            exit(1);
        }
    }

    private function declareQueues()
    {
        foreach ($this->queues as $queueName) {
            // durable quorum queue declaration
            try {
                $this->channel->queue_declare(
                    $queueName,
                    false,  // passive
                    true,   // durable
                    false,  // exclusive
                    false,  // auto_delete
                    false,  // nowait
                    ['x-queue-type' => ['S', 'quorum']]
                );
                echo "[Server] Declared quorum queue {$queueName}\n";
            } catch (Exception $e) {
                echo "[Server] Error declaring {$queueName}: {$e->getMessage()}\n";
            }
        }
    }

    public function __destruct()
    {
        if (isset($this->channel) && $this->channel) {
            @$this->channel->close();
        }
        if (isset($this->connection) && $this->connection) {
            @$this->connection->close();
        }
    }
}

if (!isset($argv[1])) {
    echo "To run: 'php servers.php (service name)'\n";
    exit(1);
}

$serviceName = $argv[1];
$server = new RabbitServer($serviceName);

$server->run();
