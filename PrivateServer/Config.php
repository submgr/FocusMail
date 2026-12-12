<?php
/*
 * Focus Mail — server settings
 * ------------------------------------------------------------
 * Your settings live here. When you update Chat.php, keep this file.
 * Opening this file directly in a browser returns 403 Forbidden.
 */

if (!defined('ADHD_MAIL')) {
    http_response_code(403);
    exit('Forbidden');
}

return [
    // The token the app uses to log in. Make it long and random.
    'access_token' => 'change-me',

    // Any OpenAI-compatible API (OpenAI, OpenRouter, Groq, Ollama, LM Studio…)
    // No trailing slash, without /chat/completions.
    'upstream_base_url' => 'https://api.openai.com/v1',
    'upstream_api_key'  => 'sk-your-key-here',

    // Model to use. For images / scanned PDFs pick a vision model (e.g. gpt-4o-mini).
    'default_model' => 'gpt-4o-mini',

    // true = always use default_model, except models listed in allowed_models.
    'force_model' => true,

    // Models the app may choose (cheap one for sorting, smart one for writing).
    // Must match the model names in the app: Settings → AI → Account.
    'allowed_models' => [
        'qwen/qwen3.8-flash',
        'google/gemini-3.8-flash',
    ],

    // Max seconds to wait for the AI.
    'timeout_seconds' => 300,

    // Biggest request accepted (images make requests bigger).
    'max_request_mb' => 25,
];
