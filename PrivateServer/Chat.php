<?php
/*
 * Focus Mail — private AI server
 * ------------------------------------------------------------
 * Settings are in Config.php (same folder). This file has no settings,
 * so you can replace it with a newer version any time.
 *
 * Upload Chat.php + Config.php to any PHP host (PHP 7.4+ with curl).
 * In the app: Settings → AI → Account → enter this file's URL and your token.
 *
 * Accepts OpenAI-style chat requests (text + images), checks the token,
 * and forwards them to any OpenAI-compatible API. Streaming is passed through live.
 */

const CHAT_PHP_VERSION = 3;

define('ADHD_MAIL', true);

function fail($code, $message) {
    if (!headers_sent()) {
        http_response_code($code);
        header('Content-Type: application/json');
    }
    echo json_encode(['error' => ['message' => $message]]);
    exit;
}

// ---- Load settings ----
if (!is_file(__DIR__ . '/Config.php')) {
    fail(500, 'Config.php is missing. Upload it next to Chat.php.');
}
$loaded = require __DIR__ . '/Config.php';
if (!is_array($loaded)) {
    fail(500, 'Config.php must return an array of settings.');
}
// Defaults keep older Config.php files working with newer Chat.php versions.
$config = array_merge([
    'access_token'      => '',
    'upstream_base_url' => 'https://api.openai.com/v1',
    'upstream_api_key'  => '',
    'default_model'     => 'gpt-4o-mini',
    'force_model'       => true,
    'allowed_models'    => [],
    'timeout_seconds'   => 300,
    'max_request_mb'    => 25,
], $loaded);

function request_token() {
    $header = $_SERVER['HTTP_AUTHORIZATION'] ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '';
    if ($header === '' && function_exists('getallheaders')) {
        foreach (getallheaders() as $name => $value) {
            if (strcasecmp($name, 'Authorization') === 0) { $header = $value; }
        }
    }
    if (stripos($header, 'Bearer ') === 0) {
        return trim(substr($header, 7));
    }
    // Some hosts strip the Authorization header; the app also sends this one.
    return trim($_SERVER['HTTP_X_ACCESS_TOKEN'] ?? '');
}

// ---- Auth ----
$token = (string)$config['access_token'];
if ($token === '' || $token === 'change-me') {
    fail(500, 'Server not set up: change access_token in Config.php');
}
if (!hash_equals($token, request_token())) {
    usleep(300000); // slow down token guessing
    fail(401, 'Invalid token');
}

// ---- GET = connection test from the app ----
if ($_SERVER['REQUEST_METHOD'] === 'GET') {
    header('Content-Type: application/json');
    echo json_encode([
        'ok'        => true,
        'version'   => CHAT_PHP_VERSION,
        'model'     => $config['default_model'],
        'allowed_models' => array_values((array)$config['allowed_models']),
        'force_model'    => (bool)$config['force_model'],
        'streaming' => function_exists('curl_init'),
        'max_request_mb' => (int)$config['max_request_mb'],
    ]);
    exit;
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    fail(405, 'Use POST');
}
if (!function_exists('curl_init')) {
    fail(500, 'PHP curl extension is not enabled on this server');
}

// ---- Read the chat request ----
$length = (int)($_SERVER['CONTENT_LENGTH'] ?? 0);
if ($length > (int)$config['max_request_mb'] * 1024 * 1024) {
    fail(413, 'Request too large. Raise max_request_mb in Config.php or attach smaller files.');
}
$raw = file_get_contents('php://input');
if ($length > 0 && $raw === '') {
    // PHP dropped the body: it's bigger than the server's post_max_size.
    fail(413, 'Request too large for this PHP server (post_max_size = ' . ini_get('post_max_size') . '). Raise post_max_size or attach smaller files.');
}
$body = json_decode($raw, true);
if (!is_array($body) || !isset($body['messages']) || !is_array($body['messages'])) {
    fail(400, 'Expected JSON with a "messages" array');
}
// The app picks a cheap model for sorting and a smart one for writing.
// It's used only if force_model is off, or the model is in allowed_models.
$requested = is_string($body['model'] ?? null) ? trim($body['model']) : '';
$allowed = in_array($requested, (array)$config['allowed_models'], true);
if ($requested === '' || ($config['force_model'] && !$allowed)) {
    $body['model'] = $config['default_model'];
}
$stream = !empty($body['stream']);

// ---- Forward to the AI provider ----
$ch = curl_init(rtrim($config['upstream_base_url'], '/') . '/chat/completions');
curl_setopt_array($ch, [
    CURLOPT_POST           => true,
    CURLOPT_POSTFIELDS     => json_encode($body),
    CURLOPT_HTTPHEADER     => [
        'Content-Type: application/json',
        'Authorization: Bearer ' . $config['upstream_api_key'],
        'Accept: ' . ($stream ? 'text/event-stream' : 'application/json'),
    ],
    CURLOPT_CONNECTTIMEOUT => 15,
    CURLOPT_TIMEOUT        => (int)$config['timeout_seconds'],
]);

if ($stream) {
    // Pass the provider's Server-Sent Events through to the app, chunk by chunk.
    @ini_set('zlib.output_compression', '0');
    @ini_set('output_buffering', '0');
    @ini_set('implicit_flush', '1');
    while (ob_get_level() > 0) { ob_end_flush(); }
    set_time_limit(0);

    $status = 0;
    $started = false;

    curl_setopt($ch, CURLOPT_HEADERFUNCTION, function ($ch, $line) use (&$status) {
        if (preg_match('#^HTTP/\S+\s+(\d+)#', $line, $m)) { $status = (int)$m[1]; }
        return strlen($line);
    });

    curl_setopt($ch, CURLOPT_WRITEFUNCTION, function ($ch, $data) use (&$status, &$started) {
        if (!$started) {
            $started = true;
            http_response_code($status ?: 200);
            if ($status >= 400) {
                header('Content-Type: application/json');
            } else {
                header('Content-Type: text/event-stream');
                header('Cache-Control: no-cache');
                header('X-Accel-Buffering: no'); // nginx: don't buffer
            }
        }
        echo $data;
        flush();
        return connection_aborted() ? 0 : strlen($data);
    });

    $ok = curl_exec($ch);
    if ($ok === false && !$started) {
        fail(502, 'Could not reach the AI provider: ' . curl_error($ch));
    }
    curl_close($ch);
    exit;
}

// Non-streaming: wait for the full reply, then return it.
curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
$response = curl_exec($ch);
if ($response === false) {
    fail(502, 'Could not reach the AI provider: ' . curl_error($ch));
}
$status = curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
curl_close($ch);

http_response_code($status ?: 502);
header('Content-Type: application/json');
echo $response;
