<?php
 namespace App\Backup\Rclone; class DropboxConfigTemplate extends ConfigTemplate { private const TYPE = "\x64\x72\157\x70\142\157\170"; private array $defaultSettings = ["\164\171\x70\x65" => self::TYPE]; public function __construct() { $this->addSettings($this->defaultSettings); } public function setToken(string $token) : void { $this->setSetting("\x74\157\x6b\145\156", $token); } }
