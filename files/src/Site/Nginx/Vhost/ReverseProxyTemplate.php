<?php
 namespace App\Site\Nginx\Vhost; use App\Site\Nginx\Vhost\Processor\ReverseProxyUrl as ReverseProxyUrlProcessor; class ReverseProxyTemplate extends Template { protected function init() : void { goto f2ed3; e1970: $reverseProxyProcessor = new ReverseProxyUrlProcessor(); goto d36df; d36df: $this->addProcessor($reverseProxyProcessor); goto d3828; f2ed3: parent::init(); goto e1970; d3828: } }
