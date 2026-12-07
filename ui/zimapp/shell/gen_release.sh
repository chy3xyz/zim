#!/bin/bash
set -e  # Exit on error

# ========== Configuration ==========
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FLUTTER_PROJECT_PATH="$(cd "$SCRIPT_DIR/.." && pwd)"
echo "FLUTTER_PROJECT_PATH: $FLUTTER_PROJECT_PATH"

# Server Configuration (host name or IP compiled into the app). Optional:
# export HOST=im.example.com before building; the Server Config page can still
# override it at runtime.
HOST="${HOST:-}"

# Pgyer Upload API — never hardcode credentials; export them in CI/local env.
# PGYER_APP_KEY is only needed for the in-app update check (dart-define below).
PGYER_API_KEY="${PGYER_API_KEY:-}"
PGYER_APP_KEY="${PGYER_APP_KEY:-}"

# Optional build-time defines. Set the matching environment variable to inject
# credentials without committing them (see docs/firebase-setup.md).
DART_DEFINE_ARGS=()
if [ -n "$HOST" ]; then
    DART_DEFINE_ARGS+=("--dart-define=ZIM_SERVER_HOST=$HOST")
fi
if [ -n "$PGYER_API_KEY" ]; then
    DART_DEFINE_ARGS+=("--dart-define=PGYER_API_KEY=$PGYER_API_KEY")
fi
if [ -n "$PGYER_APP_KEY" ]; then
    DART_DEFINE_ARGS+=("--dart-define=PGYER_APP_KEY=$PGYER_APP_KEY")
fi
for _define in FIREBASE_API_KEY FIREBASE_ANDROID_API_KEY FIREBASE_IOS_API_KEY \
               FIREBASE_ANDROID_APP_ID FIREBASE_IOS_APP_ID \
               FIREBASE_MESSAGING_SENDER_ID FIREBASE_PROJECT_ID \
               FIREBASE_STORAGE_BUCKET FIREBASE_IOS_BUNDLE_ID; do
    _value="${!_define:-}"
    if [ -n "$_value" ]; then
        DART_DEFINE_ARGS+=("--dart-define=$_define=$_value")
    fi
done

# App Configuration
ANDROID_APP_ID="com.zim.im"
IOS_BUNDLE_IDENTIFIER="com.zim.im"
APP_NAME="ZIM"

# Push Configuration (release defaults to FCM)
GETUI_APPID=""
GETUI_APPKEY=""
GETUI_APPSECRET=""
HUAWEI_APP_ID=""
PUSH_MODEL="fcm"

# ========== Functions ==========

# Show help message
show_help() {
    echo "Usage: $0 [options] [version-or-branch]"
    echo ""
    echo "Options:"
    echo "  -h, --help        Show this help message"
    echo "  --android         Build only Android"
    echo "  --ios             Build only iOS"
    echo "  --upload-only     Only upload existing builds"
    echo "  --version         Show script version"
    echo ""
    echo "Arguments:"
    echo "  version-or-branch  Git tag (e.g. v1.2.3) or branch name (builds latest of the branch)."
    echo ""
    echo "Defaults:"
    echo "  - If no version or branch is provided, the latest tag is used."
    echo ""
    echo "Examples:"
    echo "  $0                  # Build Android & iOS from latest tag"
    echo '  $0 v1.2.3           # Build specific tag'
    echo '  $0 feature/foo      # Build latest from branch feature/foo'
    echo "  $0 --android        # Build Android only (latest tag)"
    echo "  $0 --ios v1.2.3     # Build iOS for a specific tag"
    echo "  $0 --upload-only    # Only upload existing builds"
    exit 0
}

# Clean up backup files
cleanup_backups() {
    find "$FLUTTER_PROJECT_PATH" -name "*.bak" -delete
    echo "Cleaned up backup files"
}

# Upload build artifacts
upload_builds() {
    if [ -z "$PGYER_API_KEY" ]; then
        echo "PGYER_API_KEY not set; skipping Pgyer upload."
        return
    fi

    echo "Starting upload process..."
    
    # Upload APK
    if [ "$BUILD_ANDROID" = true ]; then
        APK_PATH="$FLUTTER_PROJECT_PATH/build/app/outputs/flutter-apk/app-release.apk"
        if [ -f "$APK_PATH" ]; then
            echo "Uploading APK to Pgyer..."
            cd "$FLUTTER_PROJECT_PATH/shell" || { echo "Directory not found: $FLUTTER_PROJECT_PATH/shell"; exit 1; }
            sh upload_to_pgyer.sh -k "$PGYER_API_KEY" "$APK_PATH"
        else
            echo "Warning: APK file not found: $APK_PATH"
        fi
    fi

    # Upload IPA
    if [ "$BUILD_IOS" = true ]; then
        IPA_PATH=$(ls $FLUTTER_PROJECT_PATH/build/ios/ipa/*.ipa | head -1)
        if [ -f $IPA_PATH ]; then
            echo "Uploading IPA to Pgyer..."
            cd "$FLUTTER_PROJECT_PATH/shell" || { echo "Directory not found: $FLUTTER_PROJECT_PATH/shell"; exit 1; }
            sh upload_to_pgyer.sh -k "$PGYER_API_KEY" "$IPA_PATH"
        else
            echo "Warning: IPA file not found: $IPA_PATH"
        fi
    fi

    echo "Upload completed"
}

# ========== Argument Parsing ==========

# Default values
BUILD_ANDROID=true
BUILD_IOS=true
UPLOAD_ONLY=false
VERSION=""

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            show_help
            ;;
        --android)
            BUILD_ANDROID=true
            BUILD_IOS=false
            shift
            ;;
        --ios)
            BUILD_IOS=true
            BUILD_ANDROID=false
            shift
            ;;
        --upload-only)
            UPLOAD_ONLY=true
            shift
            ;;
        --version)
            echo "gen_release.sh version 1.0.0"
            exit 0
            ;;
        -*)
            echo "Error: Unknown option $1"
            show_help
            exit 1
            ;;
        *)
            VERSION="$1"
            shift
            ;;
    esac
done

# If only upload is requested
if [ "$UPLOAD_ONLY" = true ]; then
    upload_builds
    exit 0
fi

# ========== Version Handling ==========

echo "Processing version..."

# The Flutter app version lives in ui/zimapp/pubspec.yaml. Pass a version
# override as the first argument (e.g. ./gen_release.sh 3.8.3) or let the script
# reuse whatever is already checked in.
APP_PUBSPEC="$FLUTTER_PROJECT_PATH/pubspec.yaml"
if [ -z "$VERSION" ]; then
    VERSION=$(grep '^version:' "$APP_PUBSPEC" | cut -d ' ' -f 2 | cut -d '+' -f 1)
    if [ -z "$VERSION" ]; then
        echo "Error: no version found in $APP_PUBSPEC and none provided"
        exit 1
    fi
    echo "No version specified, reusing app pubspec version: $VERSION"
fi

# Validate version format (including alpha/beta/rc and other pre-release versions)
if ! echo "$VERSION" | grep -qE '^[v]?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)*$|^alpha|^beta|^rc'; then
    echo "Error: Invalid version format '$VERSION'. Examples: 1.2.3, 1.2.3-patch, alpha1.2.3"
    exit 1
fi

VERSION_NUMBER=$(echo "$VERSION" | sed 's/^v//')
echo "Version number: $VERSION_NUMBER"

# ========== Update Flutter Project ==========

cd "$FLUTTER_PROJECT_PATH" || { echo "Flutter project directory not found"; exit 1; }

# Update push controller
PUSH_CONTROLLER_FILE="./zim_common/lib/src/controller/push_controller.dart"
if [ -f "$PUSH_CONTROLLER_FILE" ]; then
    echo "Updating push controller configuration..."
    sed -i.bak "s/const appID = '[^']*';/const appID = '$GETUI_APPID';/" "$PUSH_CONTROLLER_FILE"
    sed -i.bak "s/const appKey = '[^']*';/const appKey = '$GETUI_APPKEY';/" "$PUSH_CONTROLLER_FILE"
    sed -i.bak "s/const appSecret = '[^']*';/const appSecret = '$GETUI_APPSECRET';/" "$PUSH_CONTROLLER_FILE"
    perl -i -pe "s/PushType pushType *= *PushType\.[a-zA-Z0-9_]+/PushType pushType = PushType.${PUSH_MODEL}/" "$PUSH_CONTROLLER_FILE"
    rm -f "${PUSH_CONTROLLER_FILE}.bak"
fi

# Update Android project
if [ "$BUILD_ANDROID" = true ]; then
    echo "Updating Android project..."
    ANDROID_PROJECT_PATH="./android/app"
    
    # Update build.gradle
    GRADLE_FILE="$ANDROID_PROJECT_PATH/build.gradle"
    if [ -f "$GRADLE_FILE" ]; then
        sed -i.bak "s/applicationId \".*\"/applicationId \"$ANDROID_APP_ID\"/" "$GRADLE_FILE"
        sed -i.bak "s/GETUI_APPID    : \"[^\"]*\"/GETUI_APPID    : \"$GETUI_APPID\"/" "$GRADLE_FILE"
        sed -i.bak "s/HUAWEI_APP_ID  : \"[^\"]*\"/HUAWEI_APP_ID  : \"$HUAWEI_APP_ID\"/" "$GRADLE_FILE"
        rm -f "${GRADLE_FILE}.bak"
    fi
    
    # Update AndroidManifest.xml
    MANIFEST_FILE="$ANDROID_PROJECT_PATH/src/main/AndroidManifest.xml"
    if [ -f "$MANIFEST_FILE" ]; then
        sed -i.bak "s/android:label=\"[^\"]*\"/android:label=\"$APP_NAME\"/" "$MANIFEST_FILE"
        rm -f "${MANIFEST_FILE}.bak"
    fi
    
    # Update google-services.json if it exists
    GOOGLE_JSON_FILE="$ANDROID_PROJECT_PATH/google-services.json"
    if [ -f "$GOOGLE_JSON_FILE" ]; then
        sed -i.bak "s/\"package_name\": \"[^\"]*\"/\"package_name\": \"$ANDROID_APP_ID\"/" "$GOOGLE_JSON_FILE"
        rm -f "${GOOGLE_JSON_FILE}.bak"
    fi
    
    echo "Android project updated:"
    echo "  - Application ID: $ANDROID_APP_ID"
    echo "  - App Name: $APP_NAME"
fi

# Update iOS project
if [ "$BUILD_IOS" = true ]; then
    echo "Updating iOS project..."
    IOS_PROJECT_PATH="./ios"
    EXTENSIONS=("NotificationService" "ScreenShareBroadcastExtension")
    
    cd "$FLUTTER_PROJECT_PATH/shell" || { echo "Directory not found: $FLUTTER_PROJECT_PATH/shell"; exit 1; }
    
    if [ -f "update_bundle_identifier.rb" ]; then
        ruby update_bundle_identifier.rb "$IOS_BUNDLE_IDENTIFIER" "$FLUTTER_PROJECT_PATH" "$APP_NAME" "${EXTENSIONS[@]}"
        echo "iOS Bundle Identifier updated to: $IOS_BUNDLE_IDENTIFIER"
    else
        echo "Warning: update_bundle_identifier.rb not found, skipping iOS bundle identifier update"
    fi
fi

# Update API configuration
cd "$FLUTTER_PROJECT_PATH" || { echo "Failed to change to project directory"; exit 1; }

# Pgyer keys are injected via --dart-define (DART_DEFINE_ARGS above), not by
# rewriting source files.

# Server host is injected with --dart-define=ZIM_SERVER_HOST (see
# DART_DEFINE_ARGS above), not by rewriting source files.

# Update app version
PROJECT_PUBSPEC_FILE="$FLUTTER_PROJECT_PATH/pubspec.yaml"
if [ -f "$PROJECT_PUBSPEC_FILE" ]; then
    echo "Updating app version..."
    CURRENT_VERSION=$(grep '^version:' "$PROJECT_PUBSPEC_FILE" | cut -d ' ' -f 2)
    
    # Extract base version (e.g., 3.8.4 from 3.8.4-alpha.4-e-v1.1.11+234)
    if [[ "$CURRENT_VERSION" =~ ^([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        BASE_VERSION="${BASH_REMATCH[1]}"
    else
        # Fallback to the version from VERSION_NUMBER if pattern doesn't match
        if [[ "$VERSION_NUMBER" =~ ^([0-9]+\.[0-9]+\.[0-9]+) ]]; then
            BASE_VERSION="${BASH_REMATCH[1]}"
        else
            BASE_VERSION="1.0.0"  # Fallback version
        fi
    fi
    
    # Increment build number
    if [[ "$CURRENT_VERSION" =~ \+([0-9]+)$ ]]; then
        BUILD_NUMBER=$((BASH_REMATCH[1]))
    else
        BUILD_NUMBER=1
    fi
    
    # Create new version string (e.g., 3.8.4+234)
    NEW_VERSION="${BASE_VERSION}+${BUILD_NUMBER}"
    
    # Update pubspec.yaml
    sed -i.bak "s/^version: .*/version: $NEW_VERSION/" "$PROJECT_PUBSPEC_FILE"
    rm -f "${PROJECT_PUBSPEC_FILE}.bak"
    
    echo "App version updated to: $NEW_VERSION"
fi

# ========== Clean and Get Dependencies ==========

echo "Cleaning and getting Flutter dependencies..."
flutter clean
flutter pub get

# ========== Build Android ==========

if [ "$BUILD_ANDROID" = true ]; then
    echo "Building Flutter APK..."
    if flutter build apk --release "${DART_DEFINE_ARGS[@]}"; then
        echo "Flutter APK build succeeded"
        APK_PATH="$FLUTTER_PROJECT_PATH/build/app/outputs/flutter-apk/app-release.apk"
        echo "APK location: $APK_PATH"
    else
        echo "Flutter APK build failed"
        exit 1
    fi
fi

# ========== Build iOS ==========

if [ "$BUILD_IOS" = true ]; then
    echo "Building Flutter IPA..."
    cd ios || { echo "iOS directory not found"; exit 1; }
    
    # Clean up iOS build files
    echo "Cleaning iOS build files..."
    rm -f Podfile.lock
    rm -rf Pods
    
    # Install pods
    echo "Installing Pods..."
    pod repo update || { echo "Pod repo update failed"; exit 1; }
    pod update || { echo "Pod installation failed"; exit 1; }
    
    # Build IPA
    echo "Building IPA..."
    if flutter build ipa --release --export-method=ad-hoc "${DART_DEFINE_ARGS[@]}"; then
        echo "Flutter IPA build succeeded"
        IPA_PATH=$(ls $FLUTTER_PROJECT_PATH/build/ios/ipa/*.ipa | head -1)
        echo "IPA location: $(ls -1 $IPA_PATH | head -1)"
    else
        echo "Flutter IPA build failed"
        exit 1
    fi
fi

# ========== Upload Builds ==========

if [ "$UPLOAD_ONLY" = false ]; then
    echo "Uploading builds to Pgyer..."
    upload_builds
fi

# Clean up backup files
cleanup_backups

echo "Build process completed successfully!"
