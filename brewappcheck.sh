#!/bin/bash

# Parse command-line arguments
HIDE_UNSUPPORTED=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --hide-unsupported|-u)
            HIDE_UNSUPPORTED=true
            shift
            ;;
        --help|-h)
            echo "Usage: $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  -u, --hide-unsupported    Hide apps that are not supported by Homebrew"
            echo "  -h, --help                Show this help message"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Use --help for usage information" >&2
            exit 1
            ;;
    esac
done

echo "Building Homebrew package cache..." >&2

# Get list of Homebrew-installed items (formulae + casks)
HOMEBREW_INSTALLED=$(brew list --formula --cask 2>/dev/null | tr '[:upper:]' '[:lower:]')

# Get list of ALL available Homebrew packages
HOMEBREW_AVAILABLE=$(brew search --formula --cask 2>/dev/null | tr '[:upper:]' '[:lower:]')

# Build a list of all app paths that Homebrew installed
echo "Mapping installed casks to their apps..." >&2
declare -a HOMEBREW_INSTALLED_APP_PATHS=()
declare -a HOMEBREW_INSTALLED_APP_NAMES=()

while IFS= read -r cask; do
    if [ -n "$cask" ]; then
        # Cache brew info output once per cask (was called 3x before)
        cask_info=$(brew info --cask "$cask" 2>/dev/null)

        # Method 1: Look for app artifacts (most reliable)
        app_artifacts=$(echo "$cask_info" | grep -E "\.app\s*\(App\)" | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*(App).*//')

        # Method 2: Look for /Applications or ~/Applications paths
        app_full_paths=$(echo "$cask_info" | grep -E "^\s*(/Applications|~/Applications)/.*\.app" | sed 's|^[[:space:]]*||' | sed 's|/Contents/.*||' | sed 's|\.app$|.app|')

        # Method 3: Handle .pkg installers - try to match cask name to app name
        has_pkg=$(echo "$cask_info" | grep -E "\.pkg\s*\(Pkg\)")
        if [ -n "$has_pkg" ] && [ -z "$app_artifacts" ] && [ -z "$app_full_paths" ]; then
            cask_normalized_to_app=$(echo "$cask" | tr '-' ' ' | tr '[:upper:]' '[:lower:]')
            for app_dir in /Applications ~/Applications; do
                if [ -d "$app_dir" ]; then
                    for potential_app in "$app_dir"/*.app; do
                        if [ -d "$potential_app" ]; then
                            potential_name=$(basename "$potential_app" .app | tr '[:upper:]' '[:lower:]')
                            if [ "$potential_name" = "$cask_normalized_to_app" ]; then
                                app_artifacts="${app_artifacts}${app_artifacts:+$'\n'}$(basename "$potential_app")"
                                break 2
                            fi
                        fi
                    done
                fi
            done
        fi

        all_apps=$(echo -e "${app_artifacts}\n${app_full_paths}" | grep -v '^$' | sort -u)

        while IFS= read -r app_line; do
            if [ -n "$app_line" ]; then
                if [[ "$app_line" == *"/Applications/"* ]] || [[ "$app_line" == *"~/Applications/"* ]]; then
                    app_path=$(echo "$app_line" | sed "s|^~|$HOME|")
                    app_name_original=$(basename "$app_path" .app)
                    app_name=$(echo "$app_name_original" | tr '[:upper:]' '[:lower:]')
                else
                    app_name_original=$(echo "$app_line" | sed 's|\.app.*||')
                    app_name=$(echo "$app_name_original" | tr '[:upper:]' '[:lower:]')
                    if [ -d "/Applications/${app_name_original}.app" ]; then
                        app_path="/Applications/${app_name_original}.app"
                    elif [ -d "$HOME/Applications/${app_name_original}.app" ]; then
                        app_path="$HOME/Applications/${app_name_original}.app"
                    else
                        found_path=$(find /Applications -maxdepth 1 -iname "${app_name_original}.app" -type d 2>/dev/null | head -1)
                        if [ -n "$found_path" ]; then
                            app_path="$found_path"
                        else
                            found_path=$(find "$HOME/Applications" -maxdepth 1 -iname "${app_name_original}.app" -type d 2>/dev/null | head -1)
                            if [ -n "$found_path" ]; then
                                app_path="$found_path"
                            else
                                app_path="/Applications/${app_name_original}.app"
                            fi
                        fi
                    fi
                fi

                if [ -n "$app_name" ] && [ -n "$app_path" ]; then
                    HOMEBREW_INSTALLED_APP_NAMES+=("$app_name")
                    HOMEBREW_INSTALLED_APP_PATHS+=("$app_path")
                fi
            fi
        done <<< "$all_apps"
    fi
done < <(brew list --cask 2>/dev/null)

# Function to normalize app name to potential Homebrew formula name
# Converts: "Visual Studio Code" -> "visual-studio-code"
normalize_to_homebrew_name() {
    local name="$1"
    name=$(echo "$name" | tr '[:upper:]' '[:lower:]')
    name=$(echo "$name" | tr ' ' '-')
    name=$(echo "$name" | sed 's/[^a-z0-9-]//g')
    name=$(echo "$name" | sed 's/-\+/-/g')
    name=$(echo "$name" | sed 's/^-\|-$//g')
    echo "$name"
}

# Function to check if app is Homebrew-installed
is_installed() {
    local app_basename="$1"
    local app_path="$2"

    # Method 1: Direct path comparison against cached Homebrew-installed paths
    if [ -n "$app_path" ] && [ "${#HOMEBREW_INSTALLED_APP_PATHS[@]}" -gt 0 ]; then
        normalized_app_path=$(echo "$app_path" | sed "s|^~|$HOME|")
        if [ -e "$normalized_app_path" ]; then
            normalized_app_path=$(cd "$(dirname "$normalized_app_path")" && pwd)/$(basename "$normalized_app_path")
        fi

        for installed_path in "${HOMEBREW_INSTALLED_APP_PATHS[@]}"; do
            normalized_installed=$(echo "$installed_path" | sed "s|^~|$HOME|")
            if [ -e "$normalized_installed" ]; then
                normalized_installed=$(cd "$(dirname "$normalized_installed")" && pwd)/$(basename "$normalized_installed")
            fi
            if [ "$normalized_app_path" = "$normalized_installed" ]; then
                echo "true"
                return
            fi
        done
    fi

    # Method 2: Exact app name match in cached list
    if [ "${#HOMEBREW_INSTALLED_APP_NAMES[@]}" -gt 0 ]; then
        for installed_name in "${HOMEBREW_INSTALLED_APP_NAMES[@]}"; do
            if [ "$app_basename" = "$installed_name" ]; then
                echo "true"
                return
            fi
        done
    fi

    # Method 3: Normalized name match in cached list
    local normalized=$(normalize_to_homebrew_name "$app_basename")
    if [ "${#HOMEBREW_INSTALLED_APP_NAMES[@]}" -gt 0 ]; then
        for installed_name in "${HOMEBREW_INSTALLED_APP_NAMES[@]}"; do
            if [ "$normalized" = "$installed_name" ]; then
                echo "true"
                return
            fi
        done
    fi

    # Method 4: Exact match in installed packages list
    if echo "$HOMEBREW_INSTALLED" | grep -q "^${app_basename}$"; then
        echo "true"
        return
    fi

    # Method 5: Normalized exact match in installed packages list
    if echo "$HOMEBREW_INSTALLED" | grep -q "^${normalized}$"; then
        echo "true"
        return
    fi

    # Method 6: Partial match in installed packages list
    if echo "$HOMEBREW_INSTALLED" | grep -q "${app_basename}"; then
        echo "true"
        return
    fi

    # Method 7: Normalized partial match
    if echo "$HOMEBREW_INSTALLED" | grep -q "${normalized}"; then
        echo "true"
        return
    fi

    echo "false"
}

# Function to check if app is available/supported in Homebrew
is_supported() {
    local app_basename="$1"
    local normalized=$(normalize_to_homebrew_name "$app_basename")

    # Method 1: Exact match in available packages
    if echo "$HOMEBREW_AVAILABLE" | grep -q "^${app_basename}$"; then
        echo "true"
        return
    fi

    # Method 2: Normalized exact match
    if echo "$HOMEBREW_AVAILABLE" | grep -q "^${normalized}$"; then
        echo "true"
        return
    fi

    # Method 3: Partial match in available packages
    if echo "$HOMEBREW_AVAILABLE" | grep -q "${app_basename}"; then
        echo "true"
        return
    fi

    # Method 4: No-spaces variant (e.g. "visualstudiocode")
    local no_spaces=$(echo "$app_basename" | tr -d ' ' | tr '[:upper:]' '[:lower:]')
    if echo "$HOMEBREW_AVAILABLE" | grep -q "^${no_spaces}$"; then
        echo "true"
        return
    fi

    echo "false"
}

# Function to check if app is a macOS system app
is_system_app() {
    local app_path="$1"
    local app_basename_lower="$2"

    if [[ "$app_path" == /System/* ]]; then
        echo "true"
        return
    fi

    if [ -f "$app_path/Contents/Info.plist" ]; then
        bundle_id=$(defaults read "$app_path/Contents/Info.plist" CFBundleIdentifier 2>/dev/null)
        if [[ "$bundle_id" == com.apple.* ]]; then
            echo "true"
            return
        fi
    fi

    if [ -d "$app_path" ]; then
        owner=$(stat -f "%Su" "$app_path" 2>/dev/null)
        if [ "$owner" = "root" ] || [ "$owner" = "_system" ]; then
            if [[ "$app_path" == /Applications/* ]]; then
                bundle_id=$(defaults read "$app_path/Contents/Info.plist" CFBundleIdentifier 2>/dev/null)
                if [[ "$bundle_id" == com.apple.* ]]; then
                    echo "true"
                    return
                fi
            fi
        fi
    fi

    case "$app_basename_lower" in
        safari|pages|numbers|keynote|"quicktime player"|"system preferences"|"system settings"|"app store"|"time machine"|"disk utility"|terminal|"activity monitor"|console|"font book"|"image capture"|"photo booth"|preview|textedit|calculator|calendar|contacts|dictionary|"find my"|mail|maps|messages|music|news|notes|photos|podcasts|reminders|shortcuts|stickies|tv|"voice memos"|books|chess|home|stocks|weather|"automator"|"bluetooth file exchange"|"color sync utility"|"digital color meter"|"grapher"|"keychain access"|"migration assistant"|"network utility"|"script editor"|"system information"|"wireless diagnostics"|"airport utility"|"audio midi setup"|"boot camp assistant"|"java preferences"|"raid utility"|"x11")
            echo "true"
            return
            ;;
    esac

    echo "false"
}

# Detect install source: brew, app store, brew+app store, or direct download
detect_install_source() {
    local app_basename="$1"
    local app_path="$2"
    local via_brew
    local via_appstore

    via_brew=$(is_installed "$app_basename" "$app_path")

    # App Store apps contain a _MASReceipt folder inside the bundle
    if [ -d "$app_path/Contents/_MASReceipt" ]; then
        via_appstore="true"
    else
        via_appstore="false"
    fi

    if [ "$via_brew" = "true" ] && [ "$via_appstore" = "true" ]; then
        echo "brew+app store"
    elif [ "$via_brew" = "true" ]; then
        echo "brew"
    elif [ "$via_appstore" = "true" ]; then
        echo "app store"
    else
        echo "direct download"
    fi
}

echo "Checking applications..." >&2

# Collect all results first
declare -a app_names
declare -a install_source_results
declare -a supported_results

# Main loop through /Applications and ~/Applications
for app_dir in /Applications ~/Applications; do
    if [ -d "$app_dir" ]; then
        for app_path in "$app_dir"/*.app; do
            if [ -d "$app_path" ]; then
                app_name=$(basename "$app_path")
                app_basename="${app_name%.app}"
                app_basename_lower=$(echo "$app_basename" | tr '[:upper:]' '[:lower:]')

                if [ "$(is_system_app "$app_path" "$app_basename_lower")" = "true" ]; then
                    continue
                fi

                case "$app_basename_lower" in
                    "google sheets"|"google docs"|"google slides")
                        continue
                        ;;
                esac

                install_source=$(detect_install_source "$app_basename_lower" "$app_path")
                is_supported_result=$(is_supported "$app_basename_lower")

                app_names+=("$app_name")
                install_source_results+=("$install_source")
                supported_results+=("${is_supported_result}")
            fi
        done
    fi
done

# Print table header
printf "%-50s %-30s %-30s\n" "Application" "Supported by Homebrew?" "Install Source"
printf "%-50s %-30s %-30s\n" "$(printf '=%.0s' {1..50})" "$(printf '=%.0s' {1..30})" "$(printf '=%.0s' {1..30})"

# Print table rows (sorted by app name)
for i in "${!app_names[@]}"; do
    if [ "$HIDE_UNSUPPORTED" = "true" ] && [ "${supported_results[$i]}" != "true" ]; then
        continue
    fi
    printf "%-50s %-30s %-30s\n" "${app_names[$i]}" "${supported_results[$i]}" "${install_source_results[$i]}"
done | sort -k1,1
