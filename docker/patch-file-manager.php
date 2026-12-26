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
// /home is a symlink to /data/state/home in the Docker image, so path checks
// must compare against the resolved home directory too.
$out = str_replace(
    [
        'str_starts_with($file, $homeDirectory)',
        'str_starts_with($realpathFile, $homeDirectory)',
        'str_starts_with($resolvedTarget, $homeDirectory)',
    ],
    [
        'str_starts_with($file, realpath($homeDirectory))',
        'str_starts_with($realpathFile, realpath($homeDirectory))',
        'str_starts_with($resolvedTarget, realpath($homeDirectory))',
    ],
    $out
);
// File IDs are the path relative to the site user's home. The original code
// removes the first two path segments (/home/<user>); remove the real number
// of segments instead, because /home is a symlink to /data/state/home.
$homeSegmentCount = "count(explode('/', trim(realpath(sprintf('/home/%s', \$this->user)), '/')))";
$out = str_replace(
    [
        "\$id = implode('/', array_slice(\$realPath, 2, count(\$realPath)));",
        '$id = implode("\57", array_slice($realPath, 2, count($realPath)));',
        "\$path = array_slice(\$path, 2, count(\$path));",
    ],
    [
        "\$id = implode('/', array_slice(\$realPath, " . $homeSegmentCount . '));',
        '$id = implode(\'/\', array_slice($realPath, ' . $homeSegmentCount . '));',
        "\$path = array_slice(\$path, " . $homeSegmentCount . ');',
    ],
    $out
);
file_put_contents($file, $out);
