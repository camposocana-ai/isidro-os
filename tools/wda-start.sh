#!/bin/zsh
# tools/wda-start.sh [UDID] : start WebDriverAgent on a phone over xcodebuild (background). Log /tmp/wda-run-UDID.log.
U=${1:-00000000-0000000000000000}
K=(~/.appstoreconnect/private_keys/AuthKey_*.p8(N))
AUTH=(-allowProvisioningUpdates)
if [[ -n ${K:-} ]]; then KID=${${K[1]:t}#AuthKey_}; KID=${KID%.p8}; AUTH+=(-allowProvisioningDeviceRegistration -authenticationKeyPath $K[1] -authenticationKeyID $KID -authenticationKeyIssuerID $(cat ~/.appstoreconnect/issuer)); fi
cd ~/Desktop/Projects/WebDriverAgent && nohup xcodebuild -project WebDriverAgent.xcodeproj -scheme WebDriverAgentRunner -destination "id=$U" "${AUTH[@]}" DEVELOPMENT_TEAM=YOURTEAMID test > /tmp/wda-run-$U.log 2>&1 &
