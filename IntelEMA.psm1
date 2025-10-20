Using namespace Microsoft.PowerShell.Commands

#region Helperfunctions

<#
.Synopsis
   Invoke REST method for EMA API session
.EXAMPLE
   Invoke-EMARestMethod -Uri endpoints?computerName=$hostname -Method GET
#>
function Invoke-EMARestMethod
{
    [CmdletBinding()]
    #[OutputType([int])]
    Param
    (
        # Uri for the request minus the base url
        [Parameter(Mandatory,
                   Position=0)]
        [string]
        $Uri,

        # Body for the request
        [Parameter(Position=1)]
        [string]
        $Body,

        [Parameter(Position=2)]
        [WebRequestMethod]
        $Method = 'POST'
    )

    Begin
    {
        Write-Verbose "Checking EMA API session"
        If (!$EMASession)
        {
            Throw "No session to an Intel EMA API detected. Run command Connect-EMAServer first."
        }
        elseif ($EMASession.ExpiryTime -lt (Get-Date))
        {
            Write-Information "Session expired, refreshing..." -InformationAction Continue
            $Params = @{
                Server = $EMASession.Server
                APIVersion = $EMASession.APIVersion
                Type = $EMASession.Type
                Credential = $EMASession.Credential
            }
            Connect-EMAServer @Params
        }
    }
    Process
    {
        $Splat = @{
            Uri = "https://$($EMASession.Server)/api/$($EMASession.APIVersion)/$Uri"
            Method = $Method
            Headers = $EMASession.Headers
            ContentType = $EMASession.ContentType
        }
        if ($PSBoundParameters.Body)
        {
            $Splat.Add('Body',$Body)
        }
        Write-Verbose "Invoking the REST method"
        try
        {
            Invoke-RestMethod @Splat -ErrorAction Stop
        }
        catch
        {
            if ($_.ErrorDetails.Message)
            {
                $ErrMessage = $_.ErrorDetails.Message | ConvertFrom-Json | select -ExpandProperty Message
            }
            else
            {
                $ErrMessage = $_.Exception.Message
            }
            if ($ErrMessage -match 'expired')
            {
                Write-Verbose "Session expired, refreshing"
                If ($EMASession.Credential)
                {
                    Connect-EMAServer -Server $EMASession.Server -Credential $EMASession.Credential
                }
                else
                {
                    Connect-EMAServer -Server $EMASession.Server
                }
                Invoke-EMARestMethod @PSBoundParameters
            }
            else
            {
                Write-Error $_
            }
        }
    }
}

#endregion Helperfunctions

#region Cmdlets

<#
.Synopsis
   Connect to Intel EMA Server
.DESCRIPTION
   Connect to Intel EMA Server using provided server and possibly credentials
.EXAMPLE
   Connect-EMAServer -Server EMAServer -Credential Contoso\User001
.EXAMPLE
   Connect-EMAServer -Server EMAServer -Credential User002 -Type Regular
#>
function Connect-EMAServer
{
    param(
        # Name of the Intel EMA server
        [Parameter(Mandatory)]
        [string]
        $Server,

        # API version (E.G. v5, v7 or latest)
        [ValidatePattern('^(v\d+|latest)$')]
        [string]
        $APIVersion = 'latest',

        # Credential to connect to the server.
        [PSCredential]
        [System.Management.Automation.Credential()]
        $Credential  = [PSCredential]::Empty,

        # Type of credential
        [ValidateSet('AD','Client','Regular')]
        [string]
        $Type = 'AD'
    )

    $Params = @{
        Uri = "https://$Server/api/token"
        UseBasicParsing = $true
        Method = 'Post'
    }
    
    $FQDN = [System.Net.Dns]::GetHostByName($Server).Hostname #FQDN
    if ($Type -eq 'AD')
    {
        $Params.Uri = "https://$FQDN/api/$APIVersion/accessTokens/getUsingWindowsCredentials"
        Write-Verbose 'Using AD Authentication'
        if ($Credential -eq [PSCredential]::Empty)
        {
            If ($env:USERDNSDOMAIN)
            {
                Write-Verbose "Using Default Credential"
                $Params.Method = 'Get'
                $Params.UseDefaultCredentials = $true
            }
            else
            {
                $Credential = Get-Credential -Message 'Please enter domain credential'
                $Params.Body = @{
                    upn = $Credential.UserName
                    password = $Credential.GetNetworkCredential().Password
                }
                $Params.Credential = $Credential
            }
        }
        else 
        {
            Write-Verbose 'Adding provided credential'
            $Params.Body = @{
                upn = $Credential.UserName
                password = $Credential.GetNetworkCredential().Password
            }
            $Params.Credential = $Credential
        }  
    }
    if ($Type -eq 'Client')
    {
        Write-Verbose 'Using Client Authentication'
        if ($Credential -eq [PSCredential]::Empty)
        {
            $Credential = Get-Credential -Message 'Please enter Intel EMA client ID and client secret'  
        }
        Write-Verbose 'Adding Client Credentials Flow credential'
        $Params.Body = @{
            client_id = $Credential.GetNetworkCredential().Username
            client_secret = $Credential.GetNetworkCredential().Password
            grant_type = "client_credentials"
        }
    }
    If ($Type -eq 'Regular')
    {
        Write-Verbose 'Using Regular Authentication'
        if ($Credential -eq [PSCredential]::Empty)
        {
            $Credential = Get-Credential -Message 'Please enter Intel EMA Username and password'  
        }
        Write-Verbose 'Adding username/password credential'
        $Params.Body = @{
            username = $Credential.GetNetworkCredential().Username
            password = $psCreds.GetNetworkCredential().Password
            grant_type = "password"
        }
    }

    $Token = Invoke-RestMethod @Params
    if (!$Token) 
    {
        Write-Error -Message "Error retrieving authentication token." -TargetObject $Server -Category ConnectionError -ErrorAction Stop
    }
    $Headers = @{
        Authorization = "$($Token.token_type) $($Token.access_token)"
    }
    $EMASession = [pscustomobject]@{
        Server = $FQDN
        APIVersion = $APIVersion
        Credential = $Credential
        Type = $Type
        Headers = $Headers
        ContentType = "application/json"
        ExpiryTime = Get-Date $Token.expires
    }
    If (Get-Variable -Name EMASession -Scope Script -ErrorAction SilentlyContinue)
    {
        Set-Variable -Name EMASession -Scope Script -Value $EMASession -Visibility Private
    }
    else
    {
        New-Variable -Name EMASession -Scope Script -Value $EMASession -Visibility Private
    }
    #Invoke-Expression "function global:prompt { if (`$PSDebugContext){'[DBG][$($FQDN.Split('.')[0].ToUpper())]: PS > '}else{'[$($FQDN.Split('.')[0].ToUpper())]: PS > '}}"
}

<#
.Synopsis
   Stop Intel EMA API session
.DESCRIPTION
   Stop current Intel EMA API session
.EXAMPLE
   Disconnect-EMAServer
#>
function Disconnect-EMAServer
{
    #function global:prompt {"PS $($executionContext.SessionState.Path.CurrentLocation)$('>' * ($nestedPromptLevel + 1)) "}
    Invoke-EMARestMethod -Uri accessTokens/disableExistingToken -Method Delete
    Set-Variable -Name EMASession -Scope Script -Value $null -Force
    [System.GC]::Collect()
}

<#
.Synopsis
   Get EMA Endpoints
.DESCRIPTION
   Get Intel EMA Endpoints. Filter by name or Endpoint Group.
.EXAMPLE
   Get-EMAEndpoint
.EXAMPLE
   Get-EMAEndPoint -Name PC001
.EXAMPLE
   Get-EMAEndpointGroup -Name Desktops -SkipDetails | Get-EMAEndPoint
#>
function Get-EMAEndpoint
{
    [CmdletBinding(DefaultParameterSetName='Name')]
    [OutputType([EndPoint])]
    Param
    (
        # Name of the endpoint
        [Parameter(ValueFromPipelineByPropertyName,
                   ParameterSetName='Name',
                   Position=0)]
        [string]
        $Name,

        # Endpoint group
        [Parameter(ValueFromPipeline,
                   ParameterSetName='EndPointGroup',
                   Position=0)]
        [EndPointGroup]
        $EndpointGroup,

        # Skip details for speed
        [switch]
        $SkipDetails
    )

    Process
    {
        If ($PSBoundParameters.Name)
        {
            $Uri = "endpoints?computerName=$Name"
        }
        elseif ($PSBoundParameters.EndpointGroup)
        {
            $Uri = "endpoints?endpointGroupId=$($EndpointGroup.EndpointGroupID)"
        }
        else
        {
            $Uri = 'endpoints'
        }
        If ($PSBoundParameters.SkipDetails)
        {
            [EndPoint[]](Invoke-EMARestMethod -Uri $Uri -Method Get)
        }
        else
        {
            $EPs = [EndPoint[]](Invoke-EMARestMethod -Uri $Uri -Method Get)
            foreach ($EP in $EPs)
            {
                [System.GC]::Collect()
                $EP.GetDetails()
            }
        }
    }
}

<#
.Synopsis
   Remove EMA Endpoint (stop managing)
.DESCRIPTION
   Remove Intel EMA Endpoint from the console. This does not uninstall the agent.
.EXAMPLE
   Remove-EMAEndPoint -EndPoint PC001
.EXAMPLE
   Get-EMAEndpointGroup -Name OldDesktops | Get-EMAEndPoint -SkipDetails | Remove-EMAEndpoint -Confirm:$false
.EXAMPLE
   Get-EMAEndPoint -SkipDetails | where LastUpdate -lt (Get-Date).AddMonths(-6) | Remove-EMAEndpoint -Force
#>
function Remove-EMAEndpoint
{
    [CmdletBinding(SupportsShouldProcess,
                   ConfirmImpact='High')]
    Param
    (
        # Name of the endpoint
        [Parameter(mandatory,
                   ValueFromPipeline,
                   Position=0)]
        [EndPoint]
        $EndPoint,

        #Force deletion, skipping unprovisioning
        [switch]
        $Force
    )

    Process
    {
        $Uri = "endpoints/$($EndPoint.EndPointID)"
        If ($PSBoundParameters.Force)
        {
            Write-Verbose "Forcibly deleting $EndPoint"
            $null = Invoke-EMARestMethod -Uri $Uri -Method Delete
        }
        elseif ($EndPoint.PowerState -eq 'On')
        {
            if ($EndPoint.MEInfo.AmtProvisioningState -eq 'Provisioned')
            {
                Clear-EMAAmtSetup -EndPoint $EndPoint -ErrorAction Stop
            }
            if ($pscmdlet.ShouldProcess($EndPoint.ComputerName, "Stop managing endpoint"))
            {
                $null = Invoke-EMARestMethod -Uri $Uri -Method Delete
            }
        }
        else
        {
            $Params = @{
				Exception = "The PowerState for $EndPoint is $($EndPoint.PowerState). Make sure the endpoint is online or use -Force to skip unprovisioning."
				Category = 'ResourceUnavailable'
			}
			Write-Error @Params
        }
    }
}


<#
.Synopsis
   Get EMA Endpoint Groups
.DESCRIPTION
   Get EMA Endpoint Groups. Use Detailed switch to get full details
.EXAMPLE
   Get-EMAEndpointGroup
.EXAMPLE
   Get-EMAEndpointGroup -Name Desktops*
.EXAMPLE
   Get-EMAEndpointGroup -SkipDetails
.EXAMPLE
   Get-EMAEndpointGroup -Name *Desktops* -SkipDetails
#>
function Get-EMAEndpointGroup
{
    [CmdletBinding()]
    [OutputType([EndPointGroup])]
    Param
    (
        # Name of the endpoint
        [SupportsWildcards()]
        $Name,

        # Skip details for speed
        [switch]
        $SkipDetails
    )

    Process
    {
        
        If ($PSBoundParameters.Name -and !$PSBoundParameters.SkipDetails)
        {
            Invoke-EMARestMethod -Uri endpointgroups -Method Get | where Name -Like $Name | foreach {
                [System.GC]::Collect()
                [EndPointGroup](Invoke-EMARestMethod -Uri endpointgroups/$($_.EndpointGroupId) -Method Get)
            }
        }
        elseif ($PSBoundParameters.Name)
        {
            [EndPointGroup[]](Invoke-EMARestMethod -Uri endpointgroups -Method Get | where Name -Like $Name)
        }
        elseif ($PSBoundParameters.SkipDetails)
        {
            [EndPointGroup[]](Invoke-EMARestMethod -Uri endpointgroups -Method Get)
            
        }
        else
        {
            [EndPointGroup[]](Invoke-EMARestMethod -Uri endpointgroups -Method Get) | foreach {
                [System.GC]::Collect()
                $_.GetDetails()
            }
        }
    }
}

<#
.Synopsis
   Unprovision an endpoints' AMT Setup
.DESCRIPTION
   Unprovision an endpoints' AMT Setup
.EXAMPLE
   Clear-EMAAmtSetup -EndPoint PC001
   Unprovision AMTSetup on PC001
.EXAMPLE
   Get-EMAEndPoint -EndPointGroup $EPG | Clear-EMAAmtSetup
   Restart all endpoints in an Endpoint group
#>
function Clear-EMAAmtSetup
{
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
    [Alias('Unprovision-EMAAmtSetup')]
    Param
    (
        # Endpoint
        [Parameter(Mandatory,
                   ValueFromPipeline)]
        [EndPoint]
        $EndPoint
    )

    Process
    {
        if (!$EndPoint.MEInfo)
        {
            $EndPoint = Get-EMAEndpoint $EndPoint.ComputerName
        }
        if ($EndPoint.MEInfo.AmtProvisioningState -ne 'Provisioned')
        {
            Write-Error "The current Provisioningstate is $($EndPoint.MEInfo.AmtProvisioningState)" -TargetObject $EndPoint.ComputerName -Category InvalidOperation
        }
        elseif ($EndPoint.PowerState -eq 'On')
        {
            if ($pscmdlet.ShouldProcess($EndPoint.ComputerName, "Unprovision AMT Setup"))
            {
                $Uri = "amtSetups/endpoints/unprovision"
                $Body = ConvertTo-Json -InputObject @{
                    EndpointId = $EndPoint.EndpointID
                }
                Invoke-EMARestMethod -Uri $Uri -Method Post -Body $Body
            }
        }
        else
        {
            Write-Error "The PowerState for $EndPoint is $($EndPoint.PowerState). Make sure the endpoint is online." -Category ResourceUnavailable
        }
    }
}

<#
.Synopsis
   Sends a specified power command to an endpoint managed by Intel(R) EMA.
.DESCRIPTION
   Sends a specified power command to an endpoint managed by Intel(R) Endpoint Management Assistant 
   (Intel EMA)
.EXAMPLE
   Invoke-EMAPowerAction -EndPoint PC001 -Action PowerOn -Confirm:$false
   Power on a single endpoint
.EXAMPLE
   Get-EMAEndPoint -EndPointGroup $EPG -SkipDetails | Invoke-EMAPowerAction -Action Restart
   Restart all endpoints in an Endpoint group
#>
function Invoke-EMAPowerAction
{
    [CmdletBinding(SupportsShouldProcess)]
    Param
    (
        # Endpoint to perform poweraction on
        [Parameter(Mandatory,
                   ValueFromPipeline,
                   Position=0)]
        [EndPoint]
        $EndPoint,

        # Poweraction to perform
        [Parameter(Mandatory)]
        [PowerAction]
        $Action,

        # Wait until the poweraction has completed
        [switch]
        $Wait
    )

    Begin
    {
        $PowerOOB = @{
            PowerOn           = "endpointOOBOperations/Multiple/PowerOn"
            Sleep             = "endpointOOBOperations/Multiple/Sleep/Deep"
            Hibernate         = "endpointOOBOperations/Multiple/Hibernate"
            PowerOff          = "endpointOOBOperations/Multiple/PowerOff/Soft"
            Restart           = "endpointOOBOperations/Multiple/MasterBusReset"
            #PowerOffGraceful  = "endpointOOBOperations/Multiple/PowerOff/SoftGraceful"
            #ResetGraceful     = "endpointOOBOperations/Multiple/MasterBusReset/Graceful"
        }
        $PowerIB = @{
            PowerOff   = "endpointIBOperations/shutdown"
            Hibernate  = "endpointIBOperations/hibernate"
            Sleep      = "endpointIBOperations/sleep"
            Restart     = "endpointIBOperations/reboot"
        }
        $EndPointsOOB = [System.Collections.ArrayList]::new()
        $EndPointsIB = [System.Collections.ArrayList]::new()
    }
    Process
    {
        if ($EndPoint.PowerState -eq 'On')
        {
            Write-Verbose "Adding endpoint $Endpoint to InBand array"
            $null = $EndPointsIB.Add(@{EndpointId = $EndPoint.EndPointID})
        }
        else
        {
            Write-Verbose "Adding endpoint $Endpoint to OutOfBand array"
            $null = $EndPointsOOB.Add(@{EndpointId = $EndPoint.EndPointID})
        }
    }
    End
    {
        if ($pscmdlet.ShouldProcess("$($EndPointsOOB.count + $EndPointsIB.Count) endpoints", $Action))
        {
            If ($EndPointsOOB.Count -gt 0)
            {
                Write-Verbose "Performing action $Action on $($EndPointsOOB.Count) endpoint(s)"
                $Body = ConvertTo-Json -InputObject $EndPointsOOB
                $ResultOOB = Invoke-EMARestMethod -Uri $PowerOOB."$Action" -Body $Body -Method Post
            }
            If ($EndPointsIB.Count -gt 0)
            {
                If ($Action -eq 'PowerOn')
                {
                    Write-Error -Exception "The PowerOn action can't be performed on endpoints that are already on" -Category InvalidOperation
                }
                else
                {
                    Write-Verbose "Performing action $Action on $($EndPointsIB.Count) endpoint(s)"
                    $Body = ConvertTo-Json -InputObject $EndPointsIB
                    $ResultIB = Invoke-EMARestMethod -Uri $PowerIB."$Action" -Body $Body -Method Post
                }
            }
            If ($ResultOOB.Forbidden -or $ResultOOB.Forbidden)
            {
                $ResultOOB.Forbidden + $ResultOOB.Forbidden | foreach {
                    $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                    Write-Error -Exception "Unable to perform $Action`: Forbidden" -Category PermissionDenied -TargetObject $EP.ComputerName
                }
            }
            If ($ResultOOB.NotFound -or $ResultOOB.NotFound)
            {
                $ResultOOB.NotFound + $ResultOOB.NotFound | foreach {
                    $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                    Write-Error -Exception "Unable to perform $Action`: NotFound" -Category ObjectNotFound -TargetObject $EP.ComputerName
                }
            }
            If ($ResultOOB.BadRequest -or $ResultOOB.BadRequest)
            {
                $ResultOOB.BadRequest + $ResultOOB.BadRequest | foreach {
                    $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                    Write-Error -Exception "Unable to perform $Action`: BadRequest" -Category InvalidData -TargetObject $EP.ComputerName
                }
            }
            If ($ResultOOB.InternalServerError -or $ResultOOB.InternalServerError)
            {
                $ResultOOB.InternalServerError + $ResultOOB.InternalServerError | foreach {
                    $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                    Write-Error -Exception "Unable to perform $Action`: Internal Server Error" -Category OperationStopped -TargetObject $EP.ComputerName
                }
            }
            If ($PSBoundParameters.Wait)
            {
                $AllEndpoints = [System.Collections.ArrayList]::new($EndPointsOOB)
                $AllEndpoints.AddRange($EndPointsIB)
                $Ready = 0
                $ReadyEP = [System.Collections.ArrayList]::new()
                $Total = $AllEndpoints.Count
                switch ($Action)
                {
                    PowerOn {
                        Do
                        {
                            $AllEndpoints.ForEach{
                                [System.GC]::Collect()
                                $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                                If ($EP.PowerState -in 0,1,6)
                                {
                                    $Ready++
                                    [void]$ReadyEP.Add($EP)
                                }
                            }
                            Write-Progress -Activity "Waiting for $Total endpoint$(if ($Total -ne 1){'s'}) to power on" -PercentComplete ($Ready/$Total*100)
                            $ReadyEP.ForEach{$AllEndpoints.Remove($_)}
                            $ReadyEP.Clear()
                            Sleep -Milliseconds 500
                        }
                        Until ($Ready -eq $Total)
                    }
                    PowerOff {
                        Do
                        {
                            $AllEndpoints.ForEach{
                                [System.GC]::Collect()
                                $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                                If ($EP.PowerState -in 2,3)
                                {
                                    $Ready++
                                    [void]$ReadyEP.Add($EP)
                                }
                            }
                            Write-Progress -Activity "Waiting for $Total endpoint$(if ($Total -ne 1){'s'}) to power off" -PercentComplete ($Ready/$Total*100)
                            $ReadyEP.ForEach{$AllEndpoints.Remove($_)}
                            $ReadyEP.Clear()
                            Sleep -Milliseconds 500
                        }
                        Until ($Ready -eq $Total)
                    }
                    Restart {
                        $ReadyPowerOff = [System.Collections.ArrayList]::new()
                        Do
                        {
                            $AllEndpoints.ForEach{
                                [System.GC]::Collect()
                                $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                                If ($EP.PowerState -in 2,3)
                                {
                                    [void]$ReadyPowerOff.Add($EP)
                                }
                            }
                        }
                        Until ($ReadyPowerOff.Count -eq $Total)
                        Do
                        {
                            $AllEndpoints.ForEach{
                                [System.GC]::Collect()
                                $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                                If ($EP.PowerState -in 0,1,6)
                                {
                                    $Ready++
                                    [void]$ReadyEP.Add($EP)
                                }
                            }
                            Write-Progress -Activity "Waiting for $Total endpoint$(if ($Total -ne 1){'s'}) to restart" -PercentComplete ($Ready/$Total*100)
                            $ReadyEP.ForEach{$AllEndpoints.Remove($_)}
                            $ReadyEP.Clear()
                            Sleep -Milliseconds 500
                        }
                        Until ($Ready -eq $Total)
                    }
                    Sleep {
                        Do
                        {
                            $AllEndpoints.ForEach{
                                [System.GC]::Collect()
                                $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                                If ($EP.PowerState -eq 4)
                                {
                                    $Ready++
                                    [void]$ReadyEP.Add($EP)
                                }
                            }
                            Write-Progress -Activity "Waiting for $Total endpoint$(if ($Total -ne 1){'s'}) to sleep" -PercentComplete ($Ready/$Total*100)
                            $ReadyEP.ForEach{$AllEndpoints.Remove($_)}
                            $ReadyEP.Clear()
                            Sleep -Milliseconds 500
                        }
                        Until ($Ready -eq $Total)
                    }
                    Hibernate {
                        Do
                        {
                            $AllEndpoints.ForEach{
                                [System.GC]::Collect()
                                $EP = Invoke-EMARestMethod -Uri endpoints/$($_.EndPointID) -Method Get
                                If ($EP.PowerState -eq 5)
                                {
                                    $Ready++
                                    [void]$ReadyEP.Add($EP)
                                }
                            }
                            Write-Progress -Activity "Waiting for $Total endpoint$(if ($Total -ne 1){'s'}) to hibernate" -PercentComplete ($Ready/$Total*100)
                            $ReadyEP.ForEach{$AllEndpoints.Remove($_)}
                            $ReadyEP.Clear()
                            Sleep -Milliseconds 500
                        }
                        Until ($Ready -eq $Total)
                    }
                }
            }
        }
    }
}

function Get-EMAAmtSetup
{
    [CmdletBinding(DefaultParameterSetName='EndPoint')]
    [Alias('Get-EMAProvisioningRecord')]
    [OutputType([AMTSetup])]
    Param
    (
        # Endpoint
        [Parameter(ValueFromPipeline,
                   ParameterSetName='EndPoint',
                   Position=0)]
        [EndPoint]
        $EndPoint,

        # Endpoint group
        [Parameter(ValueFromPipeline,
                   ParameterSetName='EndPointGroup',
                   Position=0)]
        [EndPointGroup]
        $EndpointGroup
    )

    Process
    {
        If ($PSBoundParameters.EndPoint)
        {
            if ($EndPoint.PowerState -eq 'On')
            {
                $Uri = "amtSetups/endpoints/$($EndPoint.EndPointID)"
                [AMTSetup](Invoke-EMARestMethod -Uri $Uri -Method Get)
            }
            else
            {
                Write-Error "The PowerState for $EndPoint is $($EndPoint.PowerState). Make sure the endpoint is online or use -Force to skip unprovisioning." -Category ResourceUnavailable
            }
        }
        elseif ($PSBoundParameters.EndpointGroup)
        {
            $Uri = "amtSetups/auto/$($EndpointGroup.EndpointGroupID)"
            [AMTSetup[]](Invoke-EMARestMethod -Uri $Uri -Method Get)
        }
    }
}

<#
.Synopsis
   Get Audit events of Intel EMA
.DESCRIPTION
   Get Audit events of Intel EMA
.EXAMPLE
   Get-EMAAuditEvent -StartDateTime (Get-Date 8:00)
.EXAMPLE
   Get-EMAAuditEvent -Source WebApi -Action Login -StartDateTime ([Datetime]::Now).AddDays(-1)
.EXAMPLE
   Get-EMAAuditEvent -CallerName t.user@contoso.com
#>
function Get-EMAAuditEvent
{
    [CmdletBinding()]
    [OutputType([AuditEvent])]
    Param
    (
        # Source of the event
        [Source]
        $Source,

        # Action of the event
        [Action]
        $Action,

        # Name of the account that created the event
        [string]
        $CallerName,

        # Type of resource
        [ResourceType]
        $ResourceType,

        # Start date for events
        [DateTime]
        $StartDateTime,

        # End date for events
        [DateTime]
        $EndDateTime

    )

    If ($PSBoundParameters.Count -gt 0)
    {
        $Filters = $PSBoundParameters.Keys.where{$_ -notin 'verbose','debug'}.ForEach{
            Write-Verbose "Adding $_ filter to query"
            if ($PSBoundParameters[$_] -is [DateTime])
            {
                "$_=$($PSBoundParameters[$_].ToUniversalTime().ToString('o').TrimEnd('Z'))"
            }
            else
            {
                "$_=$($PSBoundParameters[$_])"
            }
        }
        $Uri = "auditEvents?$($Filters -join '&')"
    }
    else
    {
        $Uri = 'auditEvents'
    }
   [AuditEvent[]]((Invoke-EMARestMethod -Uri $Uri -Method Get))
}

#endregion Cmdlets

#region Classes

class EndPoint
{
   [string]        $ComputerName
   [string]        $EndPointGroupName
   [object]        $LastUpdate
   #[int]           $PlatformType
   [object]        $AgentVersion
   [AgentType]     $AgentType
   [PowerState]    $PowerState
   [object]        $PowerStateUpdate
   [bool]          $IsConnected
   [bool]          $IsCiraConnected
  #[int]           $NodeIdentity
   [string]        $OperatingSystem
   [int]           $NeighborsCount
   #[int]           $AgentLocalAdminMode
   [NetworkInfo[]] $NetworkInterfaces
   [MEIInfo]       $MEInfo

   hidden [string] $EndPointID
   hidden [string] $EndPointGroupID

   EndPoint ([PSCustomObject] $object)
   {
        $this.ComputerName = $object.ComputerName
        $this.EndPointGroupName = $object.EndPointGroupName
        $this.LastUpdate = Get-Date $object.LastUpdate
        #$this.PlatformType = $object.PlatformType
        $this.AgentVersion = $object.AgentVersion
        $this.AgentType = $object.AgentIdentifier
        switch ($object.PowerState)
        {
            0 {$this.PowerState = 'On'}
            1 {$this.PowerState = 'On'}
            2 {$this.PowerState = 'Off'}
            3 {$this.PowerState = 'Off'}
            4 {$this.PowerState = 'Sleep'}
            5 {$this.PowerState = 'Hibernate'}
            6 {$this.PowerState = 'On'}
        }
        $this.PowerStateUpdate = Get-Date $object.PowerStateUpdate
        $this.IsConnected = $object.IsConnected
        $this.IsCiraConnected = $object.IsCiraConnected
        #$this.NodeIdentity = $object.NodeIdentity
        $this.OperatingSystem = $object.OperatingSystem
        $this.NeighborsCount = $object.NeighborsCount
        #$this.AgentLocalAdminMode = $object.AgentLocalAdminMode
        $this.NetworkInterfaces = $object.NetworkInterfaces
        $this.MEInfo = $object.MEInfo
        $this.EndPointID = $object.EndPointID
        $this.EndPointGroupID = $object.EndPointGroupID
   }

   EndPoint ([string] $Name)
   {
        $Uri = "endpoints?computerName=$Name"
        $object = Invoke-EMARestMethod -Uri $Uri -Method Get
        if (@($object).Count -gt 1)
        {
            $Params = @{
				Exception = "Multiple endpoints found. Please use Get-EMAEndpoint command."
				Category = 'InvalidResult'
				TargetObject = $Name
			}
			Write-Error @Params
            return
        }
        $this.ComputerName = $object.ComputerName
        $this.EndPointGroupName = $object.EndPointGroupName
        $this.LastUpdate = Get-Date $object.LastUpdate
        #$this.PlatformType = $object.PlatformType
        $this.AgentVersion = $object.AgentVersion
        $this.AgentType = $object.AgentIdentifier
        switch ($object.PowerState)
        {
            0 {$this.PowerState = 'On'}
            1 {$this.PowerState = 'On'}
            2 {$this.PowerState = 'Off'}
            3 {$this.PowerState = 'Off'}
            4 {$this.PowerState = 'Sleep'}
            5 {$this.PowerState = 'Hibernate'}
            6 {$this.PowerState = 'On'}
        }
        $this.PowerStateUpdate = Get-Date $object.PowerStateUpdate
        $this.IsConnected = $object.IsConnected
        $this.IsCiraConnected = $object.IsCiraConnected
        #$this.NodeIdentity = $object.NodeIdentity
        $this.OperatingSystem = $object.OperatingSystem
        $this.NeighborsCount = $object.NeighborsCount
        #$this.AgentLocalAdminMode = $object.AgentLocalAdminMode
        $this.NetworkInterfaces = $object.NetworkInterfaces
        $this.MEInfo = $object.MEInfo
        $this.EndPointID = $object.EndPointID
        $this.EndPointGroupID = $object.EndPointGroupID
   }

   [EndPoint] GetDetails()
   {
       $Properties = Invoke-EMARestMethod -Uri endpoints/$($this.EndPointID) -Method Get
       $this.AgentVersion = [version]$Properties.AgentVersion.TrimStart('v')
       $this.OperatingSystem = $Properties.OperatingSystem
       #$this.AgentLocalAdminMode = $Properties.AgentLocalAdminMode
       $this.NetworkInterfaces = $Properties.NetworkInterfaces
       $this.MEInfo = $Properties.MEInfo
       return $this
   }

   [string] ToString()
   {
       return $this.Name
   }
}

class NetworkInfo
{
    [string] $IPv4Address
    [string] $IPv6Address
    [string] $Subnet
    [string] $Gateway
    [string] $DnsSuffix
    [string] $Mac
    [string] $GatewayMac
    [string] $Description

    NetworkInfo ([PSCustomObject]$Object)
    {
        $this.IPv4Address = $Object.IPv4Address
        $this.IPv6Address = $Object.IPv6Address
        $this.Subnet = $Object.Subnet
        $this.Gateway = $Object.Gateway
        $this.DnsSuffix = $Object.DnsSuffix
        $this.Mac = $Object.Mac
        $this.GatewayMac = $Object.GatewayMac
        $this.Description = $Object.Description
    }

    [string] ToString()
    {
        return "$($this.IPv4Address) ..."
    }
}

class MEIInfo
{
    [string]       $VersionString
    [bool]         $IsAmtEnabled
    [bool]         $CiraEnabled
    [AmtProvState] $AmtProvisioningState
    [int]          $AmtProvisioningMode
    [AmtCtrlMode]  $AmtControlMode
    [version]      $MEVersion
    [int]          $MEFWBuildNumber
    [bool]         $IsEHBC
    [bool]         $IsAmtVersionValid
    [int]          $Version
    [HwMgtCompat]  $HardwareManagementCompatibility

    MEIInfo ([PSCustomObject]$Object)
    {
        $this.VersionString = $Object.VersionString
        $this.IsAmtEnabled = $Object.IsAmtEnabled
        $this.CiraEnabled = $Object.CiraEnabled
        $this.AmtProvisioningState = $Object.AmtProvisioningState
        $this.AmtProvisioningMode = $Object.AmtProvisioningMode
        $this.AmtControlMode = $Object.AmtControlMode
        $this.MEVersion = $Object.MEVersion.TrimStart('v')
        $this.MEFWBuildNumber = $Object.MEFWBuildNumber
        $this.IsEHBC = $Object.IsEHBC
        $this.IsAmtVersionValid = $Object.IsAmtVersionValid
        $this.Version = $Object.Version
        $this.HardwareManagementCompatibility = $Object.HardwareManagementCompatibility
    }
}

class EndPointGroup
{
    [string]         $Name
    [string]         $Description
    [object]         $LastUpdated
    [int]            $UserConsentTimeout
    [PSCustomObject] $Permissions

    hidden [string] $EndpointGroupID
    hidden [string] $TenantID

    EndPointGroup ([PSCustomObject] $object)
    {
        $this.Name = $object.Name
        $this.Description = $object.Description
        if ($object.LastUpdated)
        {
            $this.LastUpdated = Get-Date $object.LastUpdated
        }
        $this.UserConsentTimeout = $object.UserConsentKVM_Timeout
        $this.Permissions = $object.Permissions
        $this.EndpointGroupID = $object.EndpointGroupID
        $this.TenantID = $object.TenantID
    }

    EndPointGroup ([string] $Name)
    {
        $object = Invoke-EMARestMethod -Uri endpointgroups -Method Get | where Name -like $Name
        $this.Name = $object.Name
        $this.Description = $object.Description
        if ($object.LastUpdated)
        {
            $this.LastUpdated = Get-Date $object.LastUpdated
        }
        $this.UserConsentTimeout = $object.UserConsentKVM_Timeout
        $this.Permissions = $object.Permissions
        $this.EndpointGroupID = $object.EndpointGroupID
        $this.TenantID = $object.TenantID
    }

    [EndPointGroup] GetDetails()
    {
       $Properties = Invoke-EMARestMethod -Uri endpointgroups/$($this.EndpointGroupID) -Method Get
       $this.Description = $Properties.Description
       if ($Properties.LastUpdated)
       {
            $this.LastUpdated = $Properties.LastUpdated
       }
       $this.UserConsentTimeout = $Properties.UserConsentKVM_Timeout
       $this.Permissions = $Properties.Permissions
       return $this
    }

    [string] ToString()
    {
       return $this.Name
    }
}

class AMTSetup
{
    [string]          $AmtSetupId
    [string]          $Type
    [string]          $PID
    [DateTime]        $Creation
    [bool]            $SetsRandomMebxPassword
    [AMTSetupProfile] $Profile
    [AmtSetupState]   $State
    [string]          $StateString
    [ExtraAmtInfo]    $ExtraAmtInfo
    [int]             $AmtProfileId
    [bool]            $SetsRandomAdminPassword

}

class ExtraAmtInfo
{
    [DateTime]  $LastUpdated
    [ExtraInfo] $HECIDriver
    [ExtraInfo] $CorporateDNS
    [ExtraInfo] $CorporateVPN
    [ExtraInfo] $IntelNic
}

class ExtraInfo
{
    [string] $Name
    [bool]   $Status
    [string] $Details
}

class AMTSetupProfile
{
    [bool]              $UsesTLS
    [bool]              $UsesCIRA
    [bool]              $UsesEmaAccount
    [string]            $CiraIntranetSuffix
    [string]            $AdminPassword
    [MebxPasswordState] $MebxPasswordState
    [string]            $ProvisionCertificateHash
    [string]            $ProvisioningDnsSuffix
    [string]            $PPS
}

class AuditEvent
{
    [DateTime]     $TimeStamp
    [Source]       $Source
    [Action]       $Action
    [String]       $Uri
    [Tenant]       $Tenant
    [String]       $ResourceName
    [ResourceType] $ResourceType
    [string]       $CallerName
    [string]       $CallerIpAddress
    [string]       $CallerUserAgent
    [string]       $Event
    [int]          $DurationInMsec

    hidden [string] $Id
    hidden [string] $ResourceId

    AuditEvent ([PSCustomObject] $Object)
    {
        $this.TimeStamp = $Object.Timestamp
        $this.Source = $Object.Source
        $this.Action = $Object.Action
        $this.Uri = $Object.Uri
        $this.Tenant = $Object.TenantId
        $this.ResourceName =  $Object.ResourceName
        $this.ResourceType = $Object.ResourceType
        $this.CallerName = $Object.CallerName
        $this.CallerIpAddress = $Object.CallerIpAddress
        $this.CallerUserAgent = $Object.CallerUserAgent
        $this.Event = $Object.Event
        $this.DurationInMsec = $Object.ExecutionDurationInMsec
        $this.Id = $Object.Id
        $this.ResourceId = $Object.ResourceId
    }

    [string] ToString()
    {
        return "[$($this.TimeStamp)] - $($this.Source): $($this.CallerName) $($this.Event)"
    }
}

class Tenant
{
    [String] $Name
    [String] $Description
    [String] $CreatedBy
    [Object] $CreatedOn
    [String] $TenantId
    [String] $ModifiedBy
    [Object] $ModifiedOn
    
    Tenant ([string]$ID)
    {
        $Object = Invoke-EMARestMethod -Uri tenants/$ID -Method Get
        $this.CreatedBy = $Object.CreatedBy
        $this.CreatedOn = Get-Date $Object.CreatedOn
        $this.TenantId = $Object.TenantID
        $this.ModifiedBy = $Object.ModifiedBy
        if ($Object.ModifiedOn)
        {
            $this.ModifiedOn = Get-Date $Object.ModifiedOn
        }
        $this.Description = $Object.Description
        $this.Name = $Object.Name
    }

    [string] ToString()
    {
        return $this.Name
    }
}

#endregion Classes

#region Enums

enum AmtProvState
{
    NotProvisioned
    InProgress
    Provisioned
}

enum MebxPasswordState
{
    DoNotSetMebxPassword = 101
    SetRandomMebxPasswordPending = 102
    SetRandomMebxPasswordFailed = 103
    SetRandomMebxPasswordSucceeded = 104
}

enum AmtSetupState
{
    Creation = 0
    PendingPhase1 = 1
    PendingPhase2 = 2
    PendingAgentPush = 3
    Invalid = 9
    Completed = 10
    PendingDeactivate = 11
    PendingDeactivateAgentPush = 12
    DeactivateCompleted = 13
    DeactivateError = 14
    RetryPhase1OnConnect = 15
    RetryPhase2OnConnect = 16
    RetryAgentPushOnConnect = 17
    RetryDeactivateOnConnect = 18
    RetryDeactivateAgentPushOnConnect = 19
}

enum AgentType
{
    Unknown
    Win32Console
    Win32Service
    Win64Console
    Win64Service
}

enum AmtCtrlMode
{
    ClientControlMode
    AdminControlMode
    Reserved
}

enum HwMgtCompat
{
    None
    AMT
    ISM
    Unknown
}

enum PowerAction
{
    PowerOn
    PowerOff
    Restart
    Sleep
    Hibernate
}

enum PowerState
{
    On
    Off
    Sleep
    Hibernate
}

enum Source
{
    Unknown
    Reserved1
    SwarmServer
    AjaxServer
    WebApi
    RecoveryServer
    ManageabilityServer
    FileActionsServer
    PlatformManager
}

enum Action
{
    NoAction
    Login
    Logout
    PageLoad
    Starting
    Stopping
    CreateAjaxCookie
    CreateRoutingCookie
    NewMesh
    PowerAction
    AccountDelete
    MeshDelete
    NodeDelete
    AlertMessage
    HttpRedirect
    TcpRedirect
    TestEvent
    AjaxKVM
    AjaxTerminal
    AjaxFiles
    WebSocketDirect
    WebSocketManagement
    Stats
    FileDownload
    FileUpload
    AddAccess
    RemoveAccess
    AmtProvisioningRecordSet
    AmtProvisioningRecordClear
    AmtProvisioningRecordAttempt
    AmtProvisioningRecordUsed
    AmtProvisioningRecordFail
    AgentConnect
    UserFeedback
    UserNodeEvent
    UserMeshEvent
    UserEvent
    AmtRedirectError
    AmtPowerActionSuccess
    AmtPowerActionFailed
    Translation
    NodeEvent
    AgentUninstalled
    NodeMovedToDifferentMesh
    ProcessAmtPreCheck
    UnexpectedError
    NewUser
    EditUser
    RemoveUser
    NewTenant
    EditTenant
    RemoveTenant
    NewGroup
    EditGroup
    RemoveGroup
    UsersInGroupAdded
    UsersInGroupRemoved
    NewRole
    UserRoleChange
    UserAddedToGroup
    UserRemovedFromGroup
    BaseRolesCreated
    AccessDenied
    WebApiEvent
    WMI
    FileDeliver
    FileExecution
    FileSearch
    FileShortOps
    New802_1xSetup
    Edit802_1xSetup
    Delete802_1xSetup
    AMTDiscovery_ByIP
    AMTDiscovery_ByIPAutomatically
    AMTDiscovery_Cancel
    AMTDiscovery_BySubnet
    AMTDiscovery_BySubnetAutomatically
    AMTDiscovery_ByIPRange
    AMTDiscovery_ByIPRangeAutomatically
    AMTDiscovery_ByLocalBroadcast
    AMTDiscovery_ByLocalBroadcastAutomatically
    NewAmtProfile
    EditAmtProfile
    DeleteAmtProfile
    NewAmtProvisioningCertificate
    NewGeneralCertificate
    DeleteAmtProvisioningCertificate
    DeleteManualProvisioning_AMTSetup
    DeleteAutoProvisioning_AMTSetup
    Provision_AMTSetup
    Unprovision_AMTSetup
    AutoProvisioningForEndpointGroup_AMTSetup
    MeshUpdate
    EndpointIBOperation_Reboot
    EndpointIBOperation_Sleep
    EndpointIBOperation_Hibernate
    EndpointIBOperation_Shutdown
    EndpointIBOperation_Alert
    EndpointOOBOperation_Multiple_PowerOn
    EndpointOOBOperation_Multiple_SleepLight
    EndpointOOBOperation_Multiple_SleepDeep
    EndpointOOBOperation_Multiple_PowerCycleOffSoft
    EndpointOOBOperation_Multiple_PowerOffHard
    EndpointOOBOperation_Multiple_Hibernate
    EndpointOOBOperation_Multiple_PowerOffSoft
    EndpointOOBOperation_Multiple_PowerCycleOffHard
    EndpointOOBOperation_Multiple_MasterBusReset
    EndpointOOBOperation_Multiple_PowerOffSoftGraceful
    EndpointOOBOperation_Multiple_PowerOffHardGraceful
    EndpointOOBOperation_Multiple_MasterBusResetGraceful
    EndpointOOBOperation_Multiple_PowerCycleOffSoftGraceful
    EndpointOOBOperation_Multiple_PowerCycleOffHardGraceful
    EndpointOOBOperations_Single_PowerOn
    EndpointOOBOperations_Single_SleepLight
    EndpointOOBOperations_Single_SleepDeep
    EndpointOOBOperations_Single_PowerCycleOffSoft
    EndpointOOBOperations_Single_PowerOffHard
    EndpointOOBOperations_Single_Hibernate
    EndpointOOBOperations_Single_PowerOffSoft
    EndpointOOBOperations_Single_PowerCycleOffHard
    EndpointOOBOperations_Single_MasterBusReset
    EndpointOOBOperations_Single_PowerOffSoftGraceful
    EndpointOOBOperations_Single_PowerOffHardGraceful
    EndpointOOBOperations_Single_MasterBusResetGraceful
    EndpointOOBOperations_Single_PowerCycleOffSoftGraceful
    EndpointOOBOperations_Single_PowerCycleOffHardGraceful
    UserGroupAssignedToEndpointGroup
    UserGroupDisassociatedFromEndpointGroup
    NewWiFiSetup
    EditWiFiSetup
    DeleteWiFiSetup
    GetAmtRoutingCookie
    ValidateAjaxCookie
    AmtWSMAN
    CheckUserAccess
    GetSwarmServerId
    MeshTargetHop
    MutliTargetHop
    EditAjaxServerSettings
    EditFileActionsServerSettings
    EditManageabilityServerSettings
    EditSwarmServerSettings
    EditWebServerSettings
    DecodeRoutingCookie
    GetCRL
    RevokeCertificate
    ResetCRL
    ResumableUploadCreate
    ResumableUploadAppend
    ResumableUploadDelete
    FileUploadRegister
    UsbrImageUpdated
    UsbrImageDeleted
    EndpointOOBOperations_Multiple_PowerCycleToIderIsoSol
    EndpointOOBOperations_Single_PowerCycleToIderIsoSol
    UsbrSessionStarted
    UsbrSessionStopped
    UsbrTempFileDeletedFromDatabase
    UsbrTempFileDeletedFromFilesystem
    UsbrTenantDirectoryDeletedFromFilesystem
    UsbrTenantFileDeletedFromFilesystem
    DosRateLimitedPreAuth
    DosRateLimitedPostAuth
    DosConnectionCount
    DosTcpIdle
    EditSecuritySettings
    DosRateLimitedHttp
    UserConsentCancel
    UserConsentChangeSpriteDisplay
    UserConsentStarted
    UserConsentSendCode
    GetServerSettingsCertificate
    ResetBootSettings
    EditRecoveryServerSettings
    StartPlatformErase
}

enum ResourceType
{
    NONE
    ROLE
    TENANT
    ENDPOINT_GROUP
    USER_GROUP
    USER
    ENDPOINT
    INTEL_AMT_SETUP
    AMTPROFILE
    WIFISETUP
    AJAXCOOKIE
    SERVERID
    AMT_PROVISIONING_CERTIFICATE
    DEFAULT
    _802_1XSETUP
    AMTDISCOVERY
    BEARER_TOKEN
    ROUTING_COOKIE
    SERVERSETTINGS
    CRL
    RESUMABLE_UPLOAD
    USBR_IMAGE
    USBR_SESSION
    USBR_ORPHAN_FILE_CLEANUP
    PORT
    SERVER_SETTINGS_CERTIFICATE
    REMOTE_ERASE
    ONE_CLICK_RECOVERY
}

#endregion Enums

Export-ModuleMember Connect-EMAServer
Export-ModuleMember Disconnect-EMAServer
Export-ModuleMember Get-EMAEndpoint
Export-ModuleMember Remove-EMAEndpoint
Export-ModuleMember Get-EMAEndpointGroup
Export-ModuleMember Get-EMAAmtSetup
Export-ModuleMember Clear-EMAAmtSetup
Export-ModuleMember Invoke-EMAPowerAction
Export-ModuleMember Get-EMAAuditEvent
Export-ModuleMember Remove-EMAEndpoint
