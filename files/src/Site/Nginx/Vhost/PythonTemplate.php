<?php
 namespace App\Site\Nginx\Vhost; use App\Site\Nginx\Vhost\Processor\PythonAppPort as PythonAppPortProcessor; class PythonTemplate extends Template { protected function init() : void { goto F89f6; F89f6: parent::init(); goto E8d9d; E8d9d: $pythonAppPortProcessor = new PythonAppPortProcessor(); goto Bb9f8; Bb9f8: $this->addProcessor($pythonAppPortProcessor); goto b56d0; b56d0: } }
