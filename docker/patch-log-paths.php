<?php
// Build-time patch for CloudPanel nginx/php log paths.
// In this image /home is a symlink to /data/state/home. nginx 1.30 refuses
// log files whose path contains a symlink ("unsafe log file path"), so site
// logs must use the real path under /data/state/home.
foreach (array_slice($argv, 1) as $file) {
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
                if (strpos($val, '/home/%s/logs/') !== false) {
                    $new = str_replace('/home/%s/logs/', '/data/state/home/%s/logs/', $val);
                    $t[1] = "'" . str_replace(['\\', "'"], ['\\\\', "\\'"], $new) . "'";
                }
            }
            $out .= $t[1];
        } else {
            $out .= $t;
        }
    }
    file_put_contents($file, $out);
}
