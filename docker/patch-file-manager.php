<?php
// Build-time patch for the standalone CloudPanel File Manager entry points.
// The original code assumes a native host install:
//   - absolute /home/clp/htdocs/app session path (handled by a symlink in the image)
//   - https:// hard-coded API URL (breaks the plain-HTTP Docker setup)
//   - relative require paths (depend on the PHP-FPM working directory)
$file = $argv[1];
$src = file_get_contents($file);
$replacements = [
    'https://%s/%s/' => '//%s/%s/',
    '../../vendor/autoload.php' => '/var/www/html/vendor/autoload.php',
    '../../.env' => '/var/www/html/.env',
    'src/File/Manager.php' => '/var/www/html/public/file-manager/src/File/Manager.php',
];
$out = '';
foreach (token_get_all($src) as $t) {
    if (is_array($t)) {
        if ($t[0] === T_CONSTANT_ENCAPSED_STRING) {
            $raw = $t[1];
            $inner = substr($raw, 1, -1);
            $val = $raw[0] === '"'
                ? stripcslashes($inner)
                : str_replace(["\\'", "\\\\"], ["'", "\\"], $inner);
            if (isset($replacements[$val])) {
                $new = $replacements[$val];
                $t[1] = "'" . str_replace(["\\", "'"], ["\\\\", "\\'"], $new) . "'";
            }
        }
        $out .= $t[1];
    } else {
        $out .= $t;
    }
}
file_put_contents($file, $out);
