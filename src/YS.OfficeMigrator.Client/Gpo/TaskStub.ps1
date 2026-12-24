# Source of the inline command in the GPO task. TaskStub.cs removes comments and line breaks and fills in the
# four placeholders. Rules for this file:
#  - every line is a complete statement; no double quotes and no percent signs (Group Policy expands those);
#  - only cmdlets, property reads and core types, so it also runs in Constrained Language Mode;
#  - it does nothing but build a trusted folder, fetch the bootstrap, check its hash and start it.
$ErrorActionPreference='Stop';
# Only the modules of Windows itself. A wrong or writable folder in the variable of the machine must not matter to SYSTEM.
$env:PSModulePath=$PSHOME+'\Modules';
$s='__SHARE__';
$l='__LOG__';
$bh='__BOOTSTRAPHASH__';
$mh='__MANIFESTHASH__';
$y=$env:ProgramData+'\YellowSpring';
$r=$y+'\OfficeMigrator';
try{
if(-not(Test-Path -LiteralPath $y)){$null=New-Item -ItemType Directory -Path $y};
if((Get-Item -LiteralPath $y -Force).Attributes -match 'ReparsePoint' -or (Get-Acl -LiteralPath $y).Sddl -notmatch '^O:(SY|BA|S-1-5-80-)'){throw 'De map YellowSpring in ProgramData is niet door het systeem aangemaakt.'};
# Whoever may rename this folder could put another one in its place. Creating files next to ours is normal and harmless.
foreach($e in (Get-Acl -LiteralPath $y).Sddl -split '\('){
$f=$e -split '[;)]';
if($f.Count -gt 5 -and $f[0] -notmatch 'D$' -and $f[1] -notmatch '^(..)*IO' -and $f[5] -notmatch '^(SY|BA|CO|OW|LA|DA|S-1-5-80-)' -and $(if($f[2] -match '^0x'){[long]$f[2] -band 0x100D0040}else{$f[2] -match '^(..)*(SD|WD|WO|DT|FA|GA)'})){throw 'Gewone gebruikers mogen de map YellowSpring in ProgramData wijzigen of hernoemen. Herstel eerst de rechten op die map.'}
};
# A normal user may create folders in ProgramData. New-Item without -Force fails when the folder appeared in between.
$new=-not(Test-Path -LiteralPath $r);
if($new){$null=New-Item -ItemType Directory -Path $r};
if((Get-Item -LiteralPath $r -Force).Attributes -match 'ReparsePoint' -or (Get-Acl -LiteralPath $r).Sddl -notmatch '^O:(SY|BA)'){throw 'De map OfficeMigrator is niet door het systeem aangemaakt.'};
$i=$env:SystemRoot+'\System32\icacls.exe';
# Marks the rights a new folder got from its parent as inherited, so the next command really removes them all.
if($new){$null=&$i $r /reset /q};
$null=&$i $r /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' /q;
$a=(Get-Acl -LiteralPath $r).Sddl;
if((($a -replace '^[^(]*','') -replace '\(A;OICI;FA;;;(SY|BA)\)','') -ne ''){throw ('De map OfficeMigrator heeft afwijkende rechten: '+$a)};
if($new -and (Get-ChildItem -LiteralPath $r -Force)){throw 'De nieuwe map OfficeMigrator was niet leeg.'};
# Finished with exactly this package: nothing to do, and no network needed to find that out.
if(Test-Path -LiteralPath ($r+'\done\'+$mh)){exit 0};
$b=$r+'\bootstrap-'+$bh.Substring(0,16)+'.ps1';
if(-not(Test-Path -LiteralPath $b) -or (Get-FileHash -LiteralPath $b -Algorithm SHA256).Hash -ne $bh){
# Away from the network: quietly try again at the next policy refresh.
if(-not(Test-Path -LiteralPath ($s+'\bootstrap.ps1'))){exit 0};
Copy-Item -LiteralPath ($s+'\bootstrap.ps1') -Destination $b -Force;
if((Get-FileHash -LiteralPath $b -Algorithm SHA256).Hash -ne $bh){Remove-Item -LiteralPath $b -Force;throw 'De bootstrap op de share hoort niet bij deze GPO. Importeer de GPO opnieuw of controleer wie het bestand heeft gewijzigd.'}
};
&$b -SharePath $s -LogPath $l -ManifestHash $mh;
}catch{
$m='Office-migratie niet gestart: '+$_.Exception.Message;
$null=&($env:SystemRoot+'\System32\eventcreate.exe') /L APPLICATION /T ERROR /SO YSOfficeMigratorStart /ID 910 /D ($m -replace [string][char]34,'');
try{@{schemaVersion=1;computer=$env:COMPUTERNAME;message=$m;languageMode=[string]$ExecutionContext.SessionState.LanguageMode;manifestHash=$mh;utc=(Get-Date -Format o)}|ConvertTo-Json|Set-Content -LiteralPath ($l+'\'+$env:COMPUTERNAME+'.start.json') -Encoding UTF8}catch{exit 1};
exit 1
}
