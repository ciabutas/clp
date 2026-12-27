<?php
// Build-time patch for phpMyAdmin behind the plain-HTTP panel port.
// CloudPanel hard-codes https:// links; the Docker panel is served over HTTP
// (or behind a TLS proxy), so use protocol-relative URLs.
$file = $argv[1];
$src = file_get_contents($file);
$out = '';
foreach (token_get_all($src) as $t) {
    if (is_array($t)) {
        if ($t[0] === T_CONSTANT_ENCAPSED_STRING) {
            $raw = $t[1];
            $inner = substr($raw, 1, -1);
            $val = $raw[0] === '"'
                ? stripcslashes($inner)
                : str_replace(["\\'", '\\\\'], ["'", '\\'], $inner);
            if (strpos($val, 'https://%s') === 0 && strpos($val, 'phpmyadmin/login.php') !== false) {
                $new = '//' . substr($val, strlen('https://'));
                $t[1] = "'" . str_replace(['\\', "'"], ['\\\\', "\\'"], $new) . "'";
            }
        }
        $out .= $t[1];
    } else {
        $out .= $t;
    }
}
file_put_contents($file, $out);
