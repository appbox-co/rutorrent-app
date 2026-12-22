<?php

require_once( dirname(__FILE__)."/../../php/util.php" );
require_once( dirname(__FILE__)."/../../php/Snoopy.class.inc" );

ignore_user_abort(true);
set_time_limit(0);

if(isset($_REQUEST["label"]))
{
	$label = function_exists('mb_strtolower')
		? mb_strtolower(rawurldecode($_REQUEST["label"]), 'utf-8')
		: strtolower(rawurldecode($_REQUEST["label"]));
	$name = getSettingsPath().'/labels';
	if(!is_dir($name))
		makeDirectory($name);
	$name.=('/'.$label.".png");
	if(is_readable($name))
	{
		sendFile( $name, "image/png" );
		exit;
	}
	$name = dirname(__FILE__)."/labels/".$label.".png";
	if(is_readable($name))
	{
		sendFile( $name, "image/png" );
		exit;
	}
}

if(isset($_REQUEST["tracker"]))
{
	$tracker = rawurldecode($_REQUEST["tracker"]);
	// Appbox: the web UI (getTrackerName in init.js) sends a host name
	// without port or user, or an IPv4 address. The .miss marker below is
	// written under this name, so anything else, which could point outside
	// the trackers directory, gets the unknown icon.
	if(!preg_match('/^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$/D', $tracker))
		$tracker = '';
	$name = dirname(__FILE__)."/trackers/".$tracker.".png";
	if(is_readable($name))
	{
		sendFile( $name, "image/png" );
		exit;
	}
	$name = getSettingsPath().'/trackers';
	if(!is_dir($name))
		makeDirectory($name);
	$name.='/';
	if(strlen($tracker))
	{
		$name.=$tracker;
		$missed = $name.'.miss';
		$name.='.ico';
		// Appbox: the web UI asks for every tracker's icon on each page load.
		// A host that did not answer kept a PHP worker busy for HTTP_TIME_OUT
		// (300 s) every time, and the image runs three workers, so the rest
		// of ruTorrent waited behind them. Now:
		// - only one worker downloads icons at a time; a request that finds
		//   the lock taken gets the unknown icon and the host is tried on a
		//   later page load;
		// - a download may take 5 s to connect and 5 s per read (Snoopy
		//   starts both again for each redirect);
		// - after a failure the host is not asked again for a week.
		if(!is_readable($name) &&
			!(is_file($missed) && (time() - filemtime($missed) < 7 * 24 * 3600)))
		{
			$lock = @fopen(dirname($name).'/.fetch.lock', 'c');
			if($lock && flock($lock, LOCK_EX | LOCK_NB))
			{
				$url = Snoopy::linkencode("http://".$tracker."/favicon.ico");
				$client = new Snoopy();
				$client->_fp_timeout = 5;
				$client->read_timeout = 5;
				@$client->fetchComplex($url);
				if($client->status==200)
					file_put_contents($name,$client->results);
				else
					@touch($missed);
				flock($lock, LOCK_UN);
			}
			if($lock)
				fclose($lock);
		}
		if(is_readable($name))
		{
			sendFile( $name, "image/x-icon" );
			exit;
		}
	}
}

header("HTTP/1.0 302 Moved Temporarily");
header("Location: ./trackers/unknown.png");
exit();
