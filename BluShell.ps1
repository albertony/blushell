#
# Unofficial PowerShell wrapper for the BluOS Web/REST API,
# served by multi-room music devices from Bluesound, NAD and others.
# See README.md for documentation of the API and more about the sources.
#
# BluOS is an advanced operating system and music management software
# (https://bluos.io). It is used in products from several brands:
#   - Bluesound, an award-winning wireless hi-res sound system
#     (https://www.bluesound.com).
#   - NAD, in several of their amplifiers, receivers and streamers
#     (https://nadelectronics.com/pages/bluos).
#   - Others, such as DALI and Monitor Audio.
#
# Sources:
#   - https://helpdesk.bluesound.com/discussions/viewtopic.php?f=4&t=2293&sid=e011c0bdf3ede3ea1aeb057de63c1da8
#   - https://github.com/venjum/bluesound
#   - Official API documentation, "BluOS Custom Integration API"
#     (https://bluos.io/downloads/)
#
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '')]
param
(
	[Parameter(HelpMessage='Default hostname or IP address of the BluOS device to control')]
	[string] $Device,

	[Parameter(HelpMessage='Port number of the REST API on the BluOS device, used for the majority of functions')]
	[uint16] $RestApiPort = 11000,

	[Parameter(HelpMessage='Port number for Web API on the BluOS device, used for a limited set of functions')]
	[uint16] $WebApiPort = 80
)

function Blu-Invoke()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[string] $Path,
		[hashtable] $Options,
		[ValidateSet('Get', 'Post', 'Delete')]
		[string] $Method = 'Get',
		[hashtable] $Headers,
		[switch] $WebApi, # Use Web API endpoint instead of the default REST API endpoint
		[switch] $RawResponse,
		[string] $OutFile # Name of the file to create when the response is an image
	)
	#$PathAndQuery = [uri]::EscapeUriString($Path).Replace("+", "%2B").Replace("#", "%23") # Additional escaping for '+' and '#' characters (but not sure if necessary), Uri escapes everything else for us (including %20 for space).
	$PathAndQuery = $Path.TrimStart('/') # Requests returned by the player start with a slash, e.g. zoneUngroup from /SyncStatus and playURL from /Browse.
	$Body = $null # Without this, a variable with the same name in the session would be used.
	if ($Method.ToLower() -eq 'post') {
		$Body = $Options
	} elseif ($Options) {
		$PathAndQuery += "?"
		foreach ($param in $Options.GetEnumerator()) {
			$PathAndQuery += [uri]::EscapeDataString($param.Key) + "="
			if ($param.Value -is [array]) {
				# Escape individual array items and then combine them with comma ',' character (not escaping the comma)
				$EscapedValues = @()
				foreach($paramValue in $param.Value) {
					$EscapedValues += [uri]::EscapeDataString($paramValue)
				}
				$PathAndQuery += $EscapedValues -join ','
			} else {
				$PathAndQuery += [uri]::EscapeDataString($param.Value)
			}
			$PathAndQuery += "&"
		}
		$PathAndQuery = $PathAndQuery.Remove($PathAndQuery.Length - 1)
	}
	$ApiUrl = "http://${Device}:$(if($WebApi){${WebApiPort}}else{${RestApiPort}})"
	Write-Verbose "Invoke-WebRequest ${ApiUrl}/${PathAndQuery} -Method ${Method}$(if($Headers){" -Headers $($Headers | ConvertTo-Json -Compress)"})$(if($Body){" -Body $($Body | ConvertTo-Json -Compress)"})"
	if ($PSCmdlet.ShouldProcess("${Device} ${Method} request ${PathAndQuery}", 'Invoke')) {
		# Not using Invoke-RestMethod, because before PowerShell 7.4 it assumes ISO-8859-1 when the
		# response header does not specify the encoding, but responses are always UTF-8.
		#$Response = Invoke-RestMethod "${ApiUrl}/${PathAndQuery}" -Method $Method -Headers $Headers -Body $Body
		$ProgressPreference = 'SilentlyContinue' # Avoid the progress bar for each request that Invoke-WebRequest shows, in contrast to Invoke-RestMethod. Only applies within this function, so no need to reset it.
		try {
			$WebResponse = Invoke-WebRequest "${ApiUrl}/${PathAndQuery}" -Method $Method -Headers $Headers -Body $Body -UseBasicParsing -ErrorAction Stop
		} catch {
			# The request failed, e.g. with "404 page not found" or because there is no connection.
			$Message = "$_".Trim()
			Write-Error -Message "Error from ${Device} on request ${PathAndQuery}: ${Message}" -Exception $_.Exception
			return
		}
		$ContentType = $WebResponse.Headers.'Content-Type'
		if ($ContentType) {
			# Note that Invoke-WebRequest already logs this in a verbose message "received 251-byte response of content type application/xml"
			Write-Verbose "Response content type header indicates ${ContentType}"
		} else {
			Write-Verbose "Response content type header missing"
		}
		if ($OutFile -and $ContentType -like 'image/*') {
			$OutFile = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutFile) # Relative to the current location in PowerShell
			[System.IO.File]::WriteAllBytes($OutFile, $WebResponse.RawContentStream.ToArray())
			Write-Verbose "Response was saved to ${OutFile}"
			return
		}
		$TextResponse = [System.Text.Encoding]::UTF8.GetString($WebResponse.RawContentStream.ToArray())
		$XmlResponse = $TextResponse -as [xml]
		if ($XmlResponse.DocumentElement) { # Expecting XML from REST API, but not from Web API ($WebApi)
			Write-Verbose "Response was successfully parsed as XML:`n${TextResponse}"
			if ($XmlResponse.DocumentElement.LocalName -eq 'error') {
				# Many errors are returned as a normal response, with the message directly in the element,
				# e.g. "<error>no collection</error>", or in child elements "message" and "detail".
				$Message = ($XmlResponse.SelectNodes('//text()') | ForEach-Object { $_.Value.Trim() }) -join ': '
				Write-Error "Error from ${Device} on request ${PathAndQuery}: ${Message}"
				if (!$RawResponse) { return }
			}
			if ($RawResponse) {
				# Return entire response as is, i.e. typically a complete XmlDocument object.
				$XmlResponse
			} else {
				# Instead of returning the complete XmlDocument object, including the xml prolog element,
				# return the XmlElement representing the document element.
				# In addition: If it is a simple element, with no attributes, and only a single XmlText
				# child node, then return the textual value as a plain string instead of the element!
				# Functions that read from a response that can be either must use -RawResponse, see Blu-Sleep.
				# Alt 1:
				#$Properties = $_ | Get-Member -MemberType Property
				#if ($Properties.Count -eq 1 -and $Properties[0].Name = '#text') {
				# Alt 2:
				#if ($XmlResponse.DocumentElement.Attributes.Count -eq 0 -and $XmlResponse.DocumentElement.ChildNodes.Count -eq 1 -and $XmlResponse.DocumentElement.ChildNodes[0].Name -eq '#text') {
				# Alt 3:
				if ($XmlResponse.DocumentElement.Attributes.Count -eq 0 -and $XmlResponse.DocumentElement.ChildNodes.Count -eq 1 -and $XmlResponse.DocumentElement.ChildNodes[0] -is [System.Xml.XmlText]) {
					$XmlResponse.DocumentElement.ChildNodes[0].Value
				} else {
					$XmlResponse.DocumentElement
				}
			}
		} else {
			Write-Verbose "Response could not be parsed as XML and will be treated as plain text:`n${TextResponse}"
			$TextResponse
		}
	}
}

#
# Player status
#

function Blu-SyncStatus()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	Blu-Invoke -Device $Device -Path SyncStatus
}
function Blu-Status()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Nullable[uint32]] $Timeout,
		[string] $ETag
	)
	# Arguments Timeout and ETag are optional, default is to return the current status immediately.
	# Specify both to wait until the status changes (long polling): ETag is the value of attribute
	# etag from the previous response, and Timeout is the maximum number of seconds to wait.
	$Options = @{}
	if ($Timeout -ne $null) {
		$Options['timeout'] = $Timeout
	}
	if ($ETag) {
		$Options['etag'] = $ETag
	}
	Blu-Invoke -Device $Device -Path Status -Options $Options
}

#
# Player identifiers (most of them from status endpoints)
#

function Blu-Device()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-SyncStatus -Device $Device).id
}
function Blu-PlayerName()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# This is the name of the player itself, also known as the room name. If it is in a group, then see
	# Blu-PlayerGroupName and Blu-PlayerFixedGroupName for the name of that. They can be the same, e.g. in a stereo pair.
	# TODO: Can be updated as well, but have not implemented that here yet.
	(Blu-SyncStatus -Device $Device).name
}
function Blu-PlayerModel()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-SyncStatus -Device $Device).model
}
function Blu-PlayerModelName()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# For the primary player (master) in a stereo pair this is "Stereo Pair", use Blu-PlayerModel to see which product it is.
	(Blu-SyncStatus -Device $Device).modelName
}
function Blu-Version()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# The BluOS version number is included in the SyncStatus output, but also returned by a dedicated endpoint.
	Blu-Invoke -Device $Device -Path GitVersion
	#(Blu-SyncStatus -Device $Device).version
}

#
# Playback
#

function Blu-State()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-Status -Device $Device).state
}
function Blu-CanSeek()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-Status -Device $Device).canSeek
}
function Blu-Play()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Nullable[uint32]] $Item,
		[Nullable[uint32]] $Seek
	)
	# Arguments Item and Seek are optional, default is to play from current position.
	# Item is song number in current play queue.
	# Seek is position in seconds of current track.
	$Options = @{}
	if ($Item -ne $null) {
		$Options['id'] = $Item
	}
	if ($Seek -ne $null) {
		$Options['seek'] = $Seek
	}
	Blu-Invoke -Device $Device -Path Play -Options $Options
}
function Blu-PlayUrl()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		$Url,
		[switch] $LegacyApi
	)
	# To play a custom stream url directly.
	# See Blu-RadioAddPreset for storing the custom stream url as a favorite,
	# using the Custom Station function in TuneIn, where you can add any streaming
	# url as a custom "radio station"
	# Implementation notes:
	# This functionality seems to be no longer officially supported, as it has
	# been replaced by the Custom Station function in TuneIn,: "TuneIn Custom Stations
	# replaces the option in BluOS 1.20.x and earlier versions to enter a custom
	# URL in the Configure Player Menu.").
	# I have found two methods that still works: One using the REST API, simply
	# requesting Play with the url as the parameter. The other is using the
	# basic web interface: http://<ip>/playurl will give you an interactive input form,
	# and an HTTP Post request with parameter "url=" containing the actual media URL will trigger
	# the playback.
	if ($LegacyApi) {
		Blu-Invoke -Device $Device -Path playurl -Options @{ url = $Url } -Method Post -WebApi
	} else {
		Blu-Invoke -Device $Device -Path Play -Options @{ url = $Url }
	}
}
function Blu-Resume()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# TODO: Same as Blu-Play, but always from current position - so just resume from pause state.
	#       Should have identical effect as "Blu-Pause -Toggle", assuming current state is paused!
	Blu-Invoke -Device $Device -Path Play
}
function Blu-Pause()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[switch] $Toggle
	)
	if ($Toggle) {
		Blu-Invoke -Device $Device -Path Pause -Options @{ toggle = 1 }
	} else {
		Blu-Invoke -Device $Device -Path Pause
	}
}
function Blu-Stop()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# Implementation note: Official app only supports play and pause,
	# not stop. When device is activated from "vacation mode" it is
	# in the stopped state.
	Blu-Invoke -Device $Device -Path Stop
}
function Blu-Skip()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# TODO: Are there parameters to be able to skip more than one entry?
	Blu-Invoke -Device $Device -Path Skip
}
function Blu-Back()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# TODO: Are there parameters to be able to move back more than one entry?
	Blu-Invoke -Device $Device -Path Back
}
function Blu-Playqueue()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Nullable[uint32]] $StartPosition,
		[Nullable[uint32]] $EndPosition
	)
	# Arguments StartPosition and EndPosition are optional zero-based indices into the playqueue,
	# giving a range including the specified start/end. For example Start=0 and End=0 gives a single,
	# the first, entry of the queue. Default start is 0 and end is last entry, without specifying
	# any of them all items will be returned.
	$Options = @{}
	if ($StartPosition -ne $null) {
		$Options['start'] = $StartPosition
	}
	if ($EndPosition -ne $null) {
		$Options['end'] = $EndPosition
	}
	Blu-Invoke -Device $Device -Path Playlist -Options $Options
}
function Blu-PlayqueueListTracks()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Nullable[uint32]] $StartPosition,
		[Nullable[uint32]] $EndPosition
	)
	(Blu-Playqueue -Device $Device -StartPosition $StartPosition -EndPosition $EndPosition).song
}
function Blu-PlayqueueDeleteTrack()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[uint32] $Position
	)
	Blu-Invoke -Device $Device -Path Delete -Options @{ id = $Position }
}
function Blu-PlayqueueMoveTrack()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[uint32] $FromPosition,
		[Parameter(Mandatory=$True)]
		[uint32] $ToPosition
	)
	Blu-Invoke -Device $Device -Path Move -Options @{ old = $FromPosition; new = $ToPosition }
}
function Blu-PlayqueueSave()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string] $Name
	)
	# Save current playqueue as new playlist
	Blu-Invoke -Device $Device -Path Save -Options @{ name = $Name }
}
function Blu-PlayqueueClear()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	Blu-Invoke -Device $Device -Path Clear
}
function Blu-Volume()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	Blu-Invoke -Device $Device -Path Volume
}
function Blu-VolumeSetPercent()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[ValidateRange(0, 100)] [byte] $Value, # Percent of configured available volume range for the player
		[switch] $TellSlaves # Also change the secondary players (slaves) in a standard group
	)
	Blu-Invoke -Device $Device -Path Volume -Options @{ level = $Value; tell_slaves = [int]$TellSlaves.IsPresent }
}
function Blu-VolumeSetDb()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[ValidateRange(-90.0, 0.0)] [double] $Value, # Limited by configured available volume range for the player, widest possible depends on the model, e.g. -90 to 0 for PULSE FLEX 2i. Values above 0 are not allowed, even if e.g. NAD C 658 goes up to 12, because writing 20 instead of -20 would then give full volume.
		[switch] $TellSlaves # Also change the secondary players (slaves) in a standard group
	)
	Blu-Invoke -Device $Device -Path Volume -Options @{ abs_db = $Value; tell_slaves = [int]$TellSlaves.IsPresent }
}
function Blu-VolumeAdjust()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[double] $Value = 2, # Relative value in dB, negative is decrease, positive is increase.
		[switch] $TellSlaves # Also change the secondary players (slaves) in a standard group
	)
	Blu-Invoke -Device $Device -Path Volume -Options @{ db = $Value; tell_slaves = [int]$TellSlaves.IsPresent }
}
function Blu-VolumeMute()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[switch] $Unmute,
		[switch] $TellSlaves # Also change the secondary players (slaves) in a standard group
	)
	Blu-Invoke -Device $Device -Path Volume -Options @{ mute = [int]!$Unmute.IsPresent; tell_slaves = [int]$TellSlaves.IsPresent }
}
function Blu-Repeat()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[ValidateSet('Playqueue', 'Track', 'Off')] $Mode
	)
	# Argument Mode is optional, default is to return current state.
	# Implementation note: Current state can also be returned from the Status method.
	$Options = @{}
	$Modes = (Get-Variable "Mode").Attributes.ValidValues
	if ($Mode) {
		$ModeCaseSensitive = $Modes -eq $Mode | Select-Object -First 1
		$State = $Modes.IndexOf($ModeCaseSensitive)
		$Options = @{ state = $State }
	}
	Blu-Invoke -Device $Device -Path Repeat -Options $Options | ForEach-Object { # Skipped when there is no response, e.g. with -WhatIf
		$Modes[$_.repeat]
	}
}
function Blu-Shuffle()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[ValidateSet('Off', 'On')] $Mode
	)
	# Argument Mode is optional, default is to return current state.
	# Implementation note: The /Shuffle request without parameters does not
	# return the current state, but turns off shuffle. To get the current state
	# we must therefore fetch it from the /Status request instead!
	$Modes = (Get-Variable "Mode").Attributes.ValidValues
	if ($Mode) {
		$ModeCaseSensitive = $Modes -eq $Mode | Select-Object -First 1
		$State = $Modes.IndexOf($ModeCaseSensitive)
		Blu-Invoke -Device $Device -Path Shuffle -Options @{ state = $State } | ForEach-Object { # Skipped when there is no response, e.g. with -WhatIf
			$Modes[[int]$_.shuffle] # May be missing from the response when off
		}
	} else {
		Blu-Status -Device $Device | ForEach-Object {
			$Modes[[int]$_.shuffle]
		}
	}
}

#
# Player grouping
#
# A group has one primary player (master), and one or more secondary players (slaves).
# Argument Device is the primary player, since it represents the entire group.
#
# There are two kinds of groups:
# - Standard group: Players can be added and removed at any time.
# - Fixed group: A stereo pair, home theater group or multi-player group. It is created and deleted as a whole,
#   and is shown as a single player in the official app. In the API it is called "zone".
#

function Blu-PlayerGroupName()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# Only the primary player (master) in a standard group returns the name, there is no output for other players.
	# A fixed group also has a group name, but only has slave elements when it is part of a standard group. See Blu-PlayerFixedGroupName.
	$SyncStatus = Blu-SyncStatus -Device $Device
	if ($SyncStatus.slave) {
		$SyncStatus.group
	}
}
function Blu-PlayerGroupAdd()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[string] $GroupName, # Default is a name generated from the names of the players
		[Parameter(Mandatory=$True)]
		[string] $SlaveIP, # Address of the secondary player (slave) to add. To add an entire fixed group, use the address of its primary player (master).
		[uint16] $SlavePort = 11000 # Different for the additional players of a device with more than one, such as NAD CI 580
	)
	# Only for standard groups, see Blu-PlayerFixedGroupCreate for fixed groups.
	$Options = @{ slave = $SlaveIP; port = $SlavePort }
	if ($GroupName) {
		$Options['group'] = $GroupName
	}
	Blu-Invoke -Device $Device -Path AddSlave -Options $Options | ForEach-Object {
		if (!$_.slave) {
			# The response is an empty addSlave element when the player did not add anyone.
			Write-Error "Error from ${Device} on request AddSlave: No player was added, maybe because ${Device} is a secondary player (slave) itself"
		}
		$_
	}
}
function Blu-PlayerGroupRemove()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string] $SlaveIP, # Address of the secondary player (slave) to remove. To remove an entire fixed group, use the address of its primary player (master).
		[uint16] $SlavePort = 11000 # Different for the additional players of a device with more than one, such as NAD CI 580
	)
	# Only for standard groups, see Blu-PlayerFixedGroupDelete for fixed groups. But the request is the same,
	# so if this is the address of the secondary player in a stereo pair, then the pair is split up.
	Blu-Invoke -Device $Device -Path RemoveSlave -Options @{ slave = $SlaveIP; port = $SlavePort } | Out-Null
}
function Blu-PlayerFixedGroupName()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# Only the primary player (master) in a fixed group returns the name, there is no output for other players.
	(Blu-SyncStatus -Device $Device).zone
}
function Blu-PlayerFixedGroupCreate()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device, # For HomeTheater this must be the player in front, which has all the front channels
		[Parameter(Mandatory=$True)]
		[ValidateSet('StereoPair', 'HomeTheater', 'MultiPlayer')] [string] $GroupType,
		[string] $GroupName, # Default is a name generated from the names of the players
		[Parameter(Mandatory=$True)]
		[string[]] $SlaveIP, # Addresses of all the secondary players (slaves), since they cannot be added later. One for StereoPair, one or two (left and right) for HomeTheater.
		[uint16[]] $SlavePort = @(11000) * $SlaveIP.Count, # One for each address, see Blu-PlayerGroupAdd
		[ValidateSet('left', 'right')] [string] $SlaveChannel = 'right', # Only for StereoPair: Side of the secondary player (slave), the primary player (master) gets the other one
		[ValidateRange(0.0, 8.0)] [double] $Distance = 1.6, # Only for HomeTheater: Meters from the listening position to the primary player (master)
		[ValidateRange(0.0, 8.0)] [double[]] $SlaveDistance = @(1.6) * $SlaveIP.Count # Only for HomeTheater: Meters from the listening position to each of the secondary players (slaves)
	)
	# TODO: HomeTheater and MultiPlayer are untested, but the requests are the same as from the official app.
	if ($SlavePort.Count -ne $SlaveIP.Count -or $SlaveDistance.Count -ne $SlaveIP.Count) {
		Write-Error "SlavePort and SlaveDistance must have one value for each address in SlaveIP"
		return
	}
	$Options = @{ slaves = $SlaveIP; ports = $SlavePort }
	if ($GroupName) {
		$Options['group'] = $GroupName
	}
	if ($GroupType -eq 'StereoPair') {
		if ($SlaveIP.Count -gt 1) {
			Write-Error "StereoPair can only have one secondary player"
			return
		}
		if ($SlaveChannel -eq 'right') {
			$Options['channelMode'] = 'left'
			$Options['slaveChannelMode'] = 'right'
		} else {
			$Options['channelMode'] = 'right'
			$Options['slaveChannelMode'] = 'left'
		}
	} elseif ($GroupType -eq 'HomeTheater') {
		$Options['channelMode'] = 'front'
		if ($SlaveIP.Count -eq 1) {
			$Options['slaveChannelMode'] = 'side' # Both sides from the same player, e.g. a POWERNODE
		} elseif ($SlaveIP.Count -eq 2) {
			$Options['slaveChannelMode'] = 'side_left', 'side_right'
		} else {
			Write-Error "HomeTheater can only have one or two secondary players"
			return
		}
		$Options['distance'] = $Distance
		$Options['slaveDistance'] = $SlaveDistance
	} else {
		$Options['channelMode'] = 'default'
		$Options['slaveChannelMode'] = @('default') * $SlaveIP.Count
	}
	Blu-Invoke -Device $Device -Path AddSlave -Options $Options
}
function Blu-PlayerFixedGroupDelete()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string[]] $SlaveIP, # Addresses of all the secondary players (slaves), i.e. (Blu-SyncStatus).zoneSlave.id except for a wireless subwoofer
		[uint16[]] $SlavePort = @(11000) * $SlaveIP.Count # One for each address, i.e. (Blu-SyncStatus).zoneSlave.port
	)
	# The primary player (master) also returns the complete request, so this can be used instead: Blu-Invoke -Path (Blu-SyncStatus).zoneUngroup
	if ($SlavePort.Count -ne $SlaveIP.Count) {
		Write-Error "SlavePort must have one value for each address in SlaveIP"
		return
	}
	Blu-Invoke -Device $Device -Path RemoveSlave -Options @{ slaves = $SlaveIP; ports = $SlavePort } | Out-Null
}

#
# Navigation
#

function Blu-Services()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-Invoke -Device $Device -Path Services).service
}
function Blu-Radios()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# Request without service parameter defaults to "service=TuneIn".
	# With service=Capture we get other enabled/connected inputs, this request
	# is performed from separate method: Blu-Sources.
	Blu-Invoke -Device $Device -Path RadioBrowse | ForEach-Object {
		$_.SelectNodes("item") # Not $_.item, since that is a built-in property of XmlElement when there are no items.
	}
}
function Blu-RadioPresets()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		$Service = "TuneIn"
	)
	# TODO: We just want the individual items, not the strange category elements, but as plain "objects"!
	# In older versions there was a separate request RadioPresets for this, now it returns an error.
	Blu-Invoke -Device $Device -Path RadioBrowse -Options @{ url = 'presets'; service = $Service } | ForEach-Object { # Skipped when there is no response, e.g. with -WhatIf
		$_.SelectNodes('//item[not(@type="form")]') # Not the form for adding a custom station, see Blu-RadioAddPreset.
	}
}
function Blu-RadioAddPreset()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		$Name,
		[Parameter(Mandatory=$True)]
		$Url,
		$Service = "TuneIn"
	)
	# Add custom stream URL as a radio preset (custom station) in TuneIn.
	# See also Blu-PlayUrl.
	# In older versions there was a separate request RadioAddPreset for this.
	Blu-Invoke -Device $Device -Path AddFavourite -Options @{ name = $Name; url = $Url; service = $Service }
}
function Blu-RadioDeletePreset()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string] $Id, # Value of preset_id from Blu-RadioPresets, e.g. s6814
		$Service = "TuneIn"
	)
	# Seems there is also a RadioDeletePreset request, but have not found out what parameters to use.
	Blu-Invoke -Device $Device -Path DeleteFavourite -Options @{ id = $Id; service = $Service }
}
function Blu-Sources()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# Request with option service=Capture returns enabled/connected inputs.
	# Requests without service parameter defaults to "service=TuneIn", this request
	# is performed from separate method: Blu-Radios.
	Blu-Invoke -Device $Device -Path RadioBrowse -Options @{ service = 'Capture' } | ForEach-Object {
		$_.SelectNodes("item") # Not $_.item, since that is a built-in property of XmlElement when there are no items.
	}
}
function Blu-Playlists()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		$Service = "LocalMusic"
	)
	# Request without service parameter defaults to "service=LocalMusic"
	Blu-Invoke -Device $Device -Path Playlists -Options @{ service = $Service } | ForEach-Object {
		$_.SelectNodes("name") # Not $_.name, since that is the name of the element itself when there are no playlists.
	}
}
function Blu-Presets()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-Invoke -Device $Device -Path Presets).preset
}
function Blu-SwitchToPreset()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[byte] $Id
	)
	# TODO/Implementation notes:
	# Response is different depending on the type of preset,
	# e.g. for TuneIn it retuns the state value "stream",
	# while for a Tidal playlist it returns a different xml response
	# indicating the service and number of entries loaded.
	Blu-Invoke -Device $Device -Path Preset -Options @{ id = $Id }
}
function Blu-SwitchToPlaylist()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string] $Name
	)
	# TODO: Untested!
	# Replaces the play queue with a playlist saved on the player, and starts playing it.
	# See Blu-Playlists for listing them, and Blu-PlayqueueSave for saving the current play queue.
	Blu-Invoke -Device $Device -Path Load -Options @{ service = 'BluOS'; name = $Name }
}
function Blu-SwitchToRadio()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string] $Url, # Value of URL from an item with type audio, e.g. TuneIn%3As6814
		[string] $Title,
		[string] $Image
	)
	# Plays a radio station. See Blu-RadioPresets and Blu-RadioSearch for finding one,
	# and Blu-PlayUrl for playing a custom stream url.
	$Options = @{ url = [System.Net.WebUtility]::UrlDecode($Url) } # The value of URL is already URL encoded, but Blu-Invoke also does that.
	if ($Title) {
		$Options['title'] = $Title
	}
	if ($Image) {
		$Options['image'] = $Image
	}
	Blu-Invoke -Device $Device -Path Play -Options $Options
}
function Blu-SwitchSource()
{
	# TODO: Blu-Sources returns the complete list, with URL and image properties
	# of each supported service!
	# TODO: Escape the image path or not? The following should work:
	# http://192.168.1.38:11000/Play?inputTypeIndex=spdif-1 (Optical Input)
	# http://192.168.1.38:11000/Play?url=Capture%3Abluez%3Abluetooth&preset_id&image=/images/BluetoothIcon.png (Bluetooth Input)
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[ValidateSet('Optical', 'Bluetooth', 'Spotify', 'RadioParadise')]
		[string] $Source
	)
	if ($Source -eq "Optical") {
		$Options = @{ inputTypeIndex = 'spdif-1' } # First optical input. Requires BluOS 4.2.0 or newer. Not using the url, because it depends on the model.
	}
	elseif ($Source -eq "Bluetooth") {
		$Options = @{ url = 'Capture:bluez:bluetooth'; preset_id = ''; image = '/images/BluetoothIcon.png' }
	}
	elseif ($Source -eq "Spotify") {
		$Options = @{ url = 'Spotify:play' }
	}
	elseif ($Source -eq "RadioParadise") {
		$Options = @{ url = 'RadioParadise:/0:20'; title = 'The Main Mix'; image = 'https://img.radioparadise.com/channels/0/0/cover_512x512/0.jpg' } # First channel in the list from /Browse?key=RadioParadise:
	}
	Blu-Invoke -Device $Device -Path Play -Options $Options
}
function Blu-Search()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)] $Query,
		$Service = "LocalMusic",
		[Parameter(Mandatory=$True)]
		[ValidateSet('Artists', 'Albums', 'Songs', 'Playlists')] $Type
	)
	# There is a separate request for each type, in older versions there was also a single
	# request Search. Returns only the first part when there are many results.
	$TypeCaseSensitive = (Get-Variable "Type").Attributes.ValidValues -eq $Type | Select-Object -First 1
	Blu-Invoke -Device $Device -Path $TypeCaseSensitive -Options @{ expr = $Query; service = $Service } | ForEach-Object { # Skipped when there is no response, e.g. with -WhatIf
		$_.SelectNodes("*[not(self::nextlink)]") # Element nextlink is the request for the next part.
	}
}
function Blu-RadioSearch()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)] $Query,
		$Service = "TuneIn"
	)
	# Request without service parameter defaults to "service=TuneIn". In older versions
	# there was a separate request RadioSearch for this.
	Blu-Invoke -Device $Device -Path RadioBrowse -Options @{ expr = $Query; service = $Service } | ForEach-Object { # Skipped when there is no response, e.g. with -WhatIf
		$_.SelectNodes("//item") # Including items grouped in categories.
	}
}
function Blu-Genres()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		$Service = "LocalMusic"
	)
	# Request without service parameter defaults to "service=LocalMusic"
	(Blu-Invoke -Device $Device -Path Genres -Options @{ service = $Service }).genre
}
function Blu-Artwork()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[string] $OutFile, # Name of the image file to create
		$Service = "LocalMusic",
		[string] $Artist, # Artist and album are for the local library, other services use the ids
		[string] $Album,
		[string] $SongId,
		[string] $AlbumId,
		[string] $ArtistId,
		[string] $PlaylistId
	)
	$Options = @{ service = $Service }
	foreach ($Name in 'artist', 'album', 'songid', 'albumid', 'artistid', 'playlistid') {
		if ($PSBoundParameters.ContainsKey($Name)) {
			$Options[$Name] = $PSBoundParameters[$Name]
		}
	}
	Blu-Invoke -Device $Device -Path Artwork -Options $Options -OutFile $OutFile
}
function Blu-Diagnostics()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# The response is a web page, which is normally also valid XML. Return only the text, with each
	# line as a separate string, so that it can be searched with Select-String.
	Blu-Invoke -Device $Device -Path diag -Options @{ print = 1 } -WebApi | ForEach-Object { # Skipped when there is no response, e.g. with -WhatIf
		$Page = if ($_ -is [System.Xml.XmlNode]) { $_.OuterXml } else { $_ }
		$Text = $Page -replace '<b>', "`n" -replace '<[^>]+>' # Start each heading on a new line, and remove all other tags
		[System.Net.WebUtility]::HtmlDecode($Text).Trim() -split '\r?\n'
	}
}

#
# Other Player functionality
#

function Blu-Audiomodes()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	# The response from /audiomodes is empty in newer BluOS versions, but the current values are
	# available from /Settings: Most of them with id audio, and bluetoothAutoplay with id capture.
	$Values = [ordered]@{}
	'audio', 'capture' | ForEach-Object {
		Blu-Invoke -Device $Device -Path Settings -Options @{ id = $_ }
	} | ForEach-Object {
		$_.SelectNodes('//setting[@value]')
	} | ForEach-Object {
		$Values[$_.GetAttribute('name')] = $_.GetAttribute('value') # Not $_.value, since that includes child elements with the same name.
	}
	[PSCustomObject] $Values
}
function Blu-BluetoothSetting()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[ValidateSet('manual', 'automatic', 'guest', 'off')] [string] $Mode
	)
	# Argument Mode is optional, default is to return current state.
	$Modes = (Get-Variable "Mode").Attributes.ValidValues
	if ($Mode) {
		$ModeCaseSensitive = $Modes -eq $Mode | Select-Object -First 1
		$State = $Modes.IndexOf($ModeCaseSensitive)
		Blu-Invoke -Device $Device -Path audiomodes -Options @{ bluetoothAutoplay = $State } -Method Post | Out-Null
	}
	Blu-Invoke -Device $Device -Path Settings -Options @{ id = 'capture' } | ForEach-Object {
		$_.SelectNodes('//setting[@name="bluetoothAutoplay"]') # Nothing if the player does not have this setting.
	} | ForEach-Object {
		$Modes[$_.GetAttribute('value')]
	}
}
function Blu-OutputMode()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[ValidateSet('default', 'left', 'right', 'mono')] [string] $Mode # Mono is only for players where the default is stereo output.
	)
	# Argument Mode is optional, default is to return current state.
	if ($Mode) {
		Blu-Invoke -Device $Device -Path audiomodes -Options @{ channelMode = $Mode.ToLower() } -Method Post | Out-Null
	}
	Blu-Invoke -Device $Device -Path Settings -Options @{ id = 'audio' } | ForEach-Object {
		$_.SelectNodes('//setting[@name="channelMode"]') # Nothing if the setting is not available, e.g. in a stereo pair.
	} | ForEach-Object {
		$_.GetAttribute('value')
	}
}
function Blu-Brightness()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		[ValidateSet('default', 'dim', 'off')]
		[string] $Brightness
	)
	# In older versions there was a separate page for this in the web interface, ledbrightness.
	Blu-Invoke -Device $Device -Path setting -Options @{ ledbrightness = $Brightness.ToLower() } | Out-Null
}
function Blu-Sleep()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[switch] $Set
	)
	# To change sleep time, it must be invoked with argument -Set, and for each
	# time it steps through the settings: 15, 30, 45, 60, 90 minutes, and off. 
	if ($Set) {
		(Blu-Invoke -Device $Device -Path Sleep -RawResponse).sleep # Raw because the default response is plain text when on, but an empty XML element when off
	} else {
		(Blu-Status -Device $Device).sleep
	}
}
function Blu-Alarms()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	(Blu-Invoke -Device $Device -Path Alarms).alarm
}
function Blu-AlarmSet()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Nullable[uint32]] $Id, # Id of existing alarm to modify, skip if creating new!
		$Enable = 1, # 1 for enabled, 0 for disabled. Default is 1 also when modifying an existing alarm, so specify 0 to keep it disabled!
		$Hour = 8,
		$Minute = 30,
		[ValidatePattern('^[01]{7}$')]
		[string] $Days = "0000000", # Bit string representing weekdays (SMTWTFS)
		$Timeout = 0, # Minutes of alarm before turning off, 0 means never.
		$Volume = 25, # Volume in percent
		$FadeIn = 0, # 0 or 1
		$Sound = "Current play queue or station", # Name of the alarm sound. To list them: Blu-Invoke -Path RadioBrowse -Options @{ service = 'Alarms' }
		$Image = "img/cover.png",
		$Url = "undefined", # Address of the alarm sound, e.g. Spotify:play. Values of URL from the list must be decoded first, with [uri]::UnescapeDataString()
		$TimeZone = "Europe/Oslo",
		[ValidatePattern('^([01][0-9]|2[0-3])[0-5][0-9]$')]
		[string] $End # Time of day to stop, e.g. 1730. Replaces Timeout, and makes it a schedule instead of an alarm.
	)
	$Names = @{ # Names used in the request
		Enable = 'enable'
		Hour = 'hour'
		Minute = 'minute'
		Days = 'days'
		Timeout = 'duration'
		Volume = 'volume'
		FadeIn = 'fadein'
		Sound = 'source'
		Image = 'image'
		Url = 'url'
		TimeZone = 'tz'
	}
	$Options = @{}
	if ($Id -ne $null) {
		$Options['id'] = $Id
	}
	foreach ($Name in $Names.Keys) {
		# When modifying an existing alarm, send only the specified arguments, to not reset the others to default values.
		if ($Id -eq $null -or $PSBoundParameters.ContainsKey($Name)) {
			$Options[$Names[$Name]] = Get-Variable $Name -ValueOnly
		}
	}
	if ($End) {
		# Same as the official app does for a schedule: Send the time to stop instead of the duration,
		# and turn off the fallback alarm (for when the network is unavailable).
		$Options.Remove('duration')
		$Options['end'] = $End
		$Options['useBackup'] = 'false'
	}
	(Blu-Invoke -Device $Device -Path Alarms -Options $Options).alarm
}
function Blu-AlarmDelete()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[Parameter(Mandatory=$True)]
		$Id
	)
	(Blu-Invoke -Device $Device -Path Alarms -Options @{ id = $Id; delete = 1 }).alarm
}
function Blu-Doorbell()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device
	)
	Blu-Invoke -Device $Device -Path Doorbell -Options @{ play = 1 }
}
function Blu-Reboot()
{
	[CmdletBinding(SupportsShouldProcess=$True)]
	param(
		[Parameter(HelpMessage='The hostname or IP address of the BluOS device to control')]
		[ValidateNotNullorEmpty()]
		[string] $Device = $Device,
		[switch] $Force
	)
	# Reboot the player device. An interactive configuration prompt will be
	# shown, unless argument Force is specified.
	# Implementation notes:
	# Using the basic web interface, http://<ip>/reboot will give you an interactive user interface
	# with buttons Yes and No (parameter "noheader=1" can be added for an even more minimalistic and
	# stand-alone web interface, without the navigation menu on top), and an HTTP Post request with
	# parameter "yes" will trigger the actual reboot.
	if ($Force -or $PSCmdlet.ShouldContinue("Are you sure you want to reboot player ${Device}", "Confirm reboot")) {
		Blu-Invoke -Device $Device -Path reboot -Options @{ noheader = 1; yes = 1 } -Method Post -WebApi
	}
}
