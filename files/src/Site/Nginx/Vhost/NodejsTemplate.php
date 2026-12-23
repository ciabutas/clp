<?php
 namespace App\Site\Nginx\Vhost; use App\Site\Nginx\Vhost\Processor\NodejsAppPort as NodejsAppPortProcessor; class NodejsTemplate extends Template { protected function init() : void { goto ff865; f7f34: $this->addProcessor($nodejsAppPortProcessor); goto Dce9a; ff865: parent::init(); goto c813d; c813d: $nodejsAppPortProcessor = new NodejsAppPortProcessor(); goto f7f34; Dce9a: } }
