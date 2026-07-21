# Deep Links Configuration

## Android App Links

Domain: `m.parktrack.live`

### Missing Production Fingerprint
The current `web/.well-known/assetlinks.json` contains a placeholder SHA-256 fingerprint. 

**Action required:**
Replace `00:00:00:00...` with the actual production SHA-256 fingerprint from the Google Play Console (Release > Setup > App Integrity > App signing certificate).

### Testing
To test the integration locally:
1. Ensure the app is installed.
2. Run:
   ```bash
   adb shell am start -a android.intent.action.VIEW \
       -c android.intent.category.BROWSABLE \
       -d "https://m.parktrack.live/map" com.parktrack.mobile
   ```
