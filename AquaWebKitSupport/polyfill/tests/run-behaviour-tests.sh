#!/bin/bash
# Behaviour tests for the polyfill layer, run against the built polyfill/build/ products.
set -uo pipefail

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/polyfill-env.sh"
. "$REPO/AquaWebKitSupport/scripts/host-headers.sh"

REAL_CLANG="$CLANG"
REAL_CLANGXX="$CLANGXX"
run_clang() {
    "$REAL_CLANG" "$@" 2>&1 | tee -a /tmp/wk_build.log
    return ${PIPESTATUS[0]}
}
run_clangxx() {
    "$REAL_CLANGXX" "$@" 2>&1 | tee -a /tmp/wk_build.log
    return ${PIPESTATUS[0]}
}
CLANG=run_clang
CLANGXX=run_clangxx

TBEHAV="$POLY/tests/behaviour"
OBJ="$(mktemp -d "${TMPDIR:-/tmp}/polybehaviour.XXXXXX")"
T="$OBJ/tests"
trap 'rm -rf "$OBJ"' EXIT
mkdir -p "$T" "$OBJ/methods" "$OBJ/mech"

PROBE_LIBS="$OUT/libpolyfill.a $REPO/AquaWebKitSupport/deps/build/lib/libots.a $REPO/AquaWebKitSupport/deps/build/lib/libwoff2dec.a $REPO/AquaWebKitSupport/deps/build/lib/libbrotlidec.a $REPO/AquaWebKitSupport/deps/build/lib/libbrotlicommon.a $REPO/AquaWebKitSupport/deps/build/lib/libpng16.a $REPO/AquaWebKitSupport/deps/build/lib/libtiff.a $REPO/AquaWebKitSupport/deps/build/lib/libjpeg.a $REPO/AquaWebKitSupport/deps/build/lib/libicucore.78.dylib $REPO/AquaWebKitSupport/deps/build/lib/libpsl.5.dylib $REPO/AquaWebKitSupport/deps/build/lib/libcrypto.dylib -L$REPO/AquaWebKitSupport/deps/build/lib -lc++ -Wl,-rpath,$REPO/AquaWebKitSupport/deps/build/lib -framework Foundation -framework CoreFoundation -framework CFNetwork -framework CoreGraphics -framework IOSurface -framework CoreText -framework Security -framework CoreMedia -Wl,-rpath,$OUT -lbsm -lsandbox -lobjc $REPO/AquaWebKitSupport/deps/build/lib/libz.1.dylib"
ICU_LIBS="$REPO/AquaWebKitSupport/deps/build/lib/libicucore.78.dylib -lc++"

APPKIT_OBJECT_STATE=unbuilt
FOUNDATION_OBJECT_STATE=unbuilt
FOUNDATIONCODING_OBJECT_STATE=unbuilt
AVFOUNDATION_OBJECT_STATE=unbuilt
QUARTZCORE_OBJECT_STATE=unbuilt
CRYPTOKITPRIVATE_OBJECT_STATE=unbuilt
SELREF_OBJECT_STATE=unbuilt
COREIMAGE_OBJECT_STATE=unbuilt

build_method_object() {
    local unit="$1" state source
    case "$unit" in
        AppKit)
            state="$APPKIT_OBJECT_STATE"
            source="$PF/methods/AppKit.m"
            ;;
        Foundation)
            state="$FOUNDATION_OBJECT_STATE"
            source="$PF/methods/Foundation.m"
            ;;
        FoundationCoding)
            state="$FOUNDATIONCODING_OBJECT_STATE"
            source="$PF/methods/FoundationCoding.m"
            ;;
        AVFoundation)
            state="$AVFOUNDATION_OBJECT_STATE"
            source="$PF/methods/AVFoundation.m"
            ;;
        CoreImage)
            state="$COREIMAGE_OBJECT_STATE"
            source="$PF/methods/CoreImage.m"
            ;;
        QuartzCore)
            state="$QUARTZCORE_OBJECT_STATE"
            source="$PF/methods/QuartzCore.m"
            ;;
        CryptoKitPrivate)
            state="$CRYPTOKITPRIVATE_OBJECT_STATE"
            source="$PF/methods/CryptoKitPrivate.m"
            ;;
        *)
            return 1
            ;;
    esac
    [ "$state" = built ] && return 0
    [ "$state" = failed ] && return 1
    if "$CLANG" -c $MODERN $BLOCKCF $(methods_unitinc "$source") \
            -DWK_POLYFILL_UNIT="$unit" -o "$OBJ/methods/$unit.o" "$source"; then
        case "$unit" in
            AppKit) APPKIT_OBJECT_STATE=built ;;
            Foundation) FOUNDATION_OBJECT_STATE=built ;;
            FoundationCoding) FOUNDATIONCODING_OBJECT_STATE=built ;;
            AVFoundation) AVFOUNDATION_OBJECT_STATE=built ;;
            QuartzCore) QUARTZCORE_OBJECT_STATE=built ;;
            CryptoKitPrivate) CRYPTOKITPRIVATE_OBJECT_STATE=built ;;
            CoreImage) COREIMAGE_OBJECT_STATE=built ;;
        esac
        return 0
    fi
    case "$unit" in
        AppKit) APPKIT_OBJECT_STATE=failed ;;
        Foundation) FOUNDATION_OBJECT_STATE=failed ;;
        FoundationCoding) FOUNDATIONCODING_OBJECT_STATE=failed ;;
        AVFoundation) AVFOUNDATION_OBJECT_STATE=failed ;;
        QuartzCore) QUARTZCORE_OBJECT_STATE=failed ;;
        CryptoKitPrivate) CRYPTOKITPRIVATE_OBJECT_STATE=failed ;;
        CoreImage) COREIMAGE_OBJECT_STATE=failed ;;
    esac
    return 1
}

build_selref_object() {
    [ "$SELREF_OBJECT_STATE" = built ] && return 0
    [ "$SELREF_OBJECT_STATE" = failed ] && return 1
    if "$CLANG" -c $MODERN $INC -DWK_POLYFILL_UNIT=mechanism \
            -o "$OBJ/mech/wk_selref_scope.o" "$MECH/wk_selref_scope.m"; then
        SELREF_OBJECT_STATE=built
        return 0
    fi
    SELREF_OBJECT_STATE=failed
    return 1
}

prepare_method_objects() {
    build_method_object "$1" && build_selref_object
}

matches_filter() {
    local name="$1" filter
    shift
    [ "$#" -eq 0 ] && return 0
    for filter in "$@"; do
        case "$name" in
            *"$filter"*) return 0 ;;
        esac
    done
    return 1
}

PASSED=0
FAILED=0
SELECTED=0
run_probe() {
    local name="$1" rc
    shift
    matches_filter "$name" "$@" || return 0
    SELECTED=$((SELECTED + 1))
    echo "### behaviour: $name"
    if "probe_$name"; then
        PASSED=$((PASSED + 1))
        echo "PASS $name"
    else
        rc=$?
        FAILED=$((FAILED + 1))
        echo "FAIL $name (exit $rc)"
    fi
}

probe_accent_color() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/accent_color" "$TBEHAV/AppKit-accent-color.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/accent_color"
}

probe_date_components_formatter() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/date_components_formatter" "$TBEHAV/Foundation-date-components-formatter.m" \
        "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/date_components_formatter" en_US &&
        "$T/date_components_formatter" fr_FR &&
        "$T/date_components_formatter" de_DE &&
        "$T/date_components_formatter" ru_RU
}

probe_declared_types() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/declared_types" "$TBEHAV/UniformTypeIdentifiers-declared-types.m" \
        $PROBE_LIBS -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" &&
        "$T/declared_types"
}

probe_scrolling_axis_filter() {
    /usr/bin/python "$TBEHAV/AppKit-scrolling-axis-filter.py" "$OUT/libpolyfill_classes.dylib"
}

probe_pasteboard_expiration() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/pasteboard_expiration" "$TBEHAV/AppKit-pasteboard-expiration.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        mkdir -p "$T/Helpers" &&
        cp -f "$OUT/pasteboard-expiration" "$T/Helpers/pasteboard-expiration" &&
        "$T/pasteboard_expiration"
}

probe_pasteboard_data_without_conversion() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/pasteboard_data_without_conversion" "$TBEHAV/AppKit-pasteboard-data-without-conversion.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/pasteboard_data_without_conversion" &&
        "$T/pasteboard_data_without_conversion" -NSPasteboardConvertsFileReferenceURLsToFilePathURLs YES
}

probe_share_picker_popover() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/share_picker_popover" "$TBEHAV/AppKit-share-picker-popover.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/share_picker_popover"
}

probe_popover_focus() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/popover_focus" "$TBEHAV/AppKit-popover-focus.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/popover_focus"
}

probe_level_indicator_direction() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/level_indicator_direction" "$TBEHAV/AppKit-level-indicator-direction.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/level_indicator_direction"
}

probe_touch_bar() {
    prepare_method_objects AppKit &&
        "$CLANG" $HOST $INC -fno-objc-arc -fobjc-weak -o "$T/touch_bar" "$TBEHAV/AppKit-touch-bar.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/touch_bar"
}

probe_scrollview_insets() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/scrollview_insets" "$TBEHAV/AppKit-scrollview-insets.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/scrollview_insets"
}

probe_text_field_line_cap() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/text_field_line_cap" "$TBEHAV/AppKit-text-field-line-cap.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/text_field_line_cap" &&
        "$T/text_field_line_cap" -NSStringDrawingTypesetterBehavior 4
}

probe_color_popover_top_bar() {
    "$CLANG" $MODERN $INC -fno-objc-arc -I"$PF/methods" -o "$T/color_popover_top_bar" "$TBEHAV/AppKit-color-popover-top-bar.m" \
        -framework AppKit -framework Foundation -lobjc &&
        "$T/color_popover_top_bar"
}

probe_dispatch_activate() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/dispatch_activate" "$TBEHAV/libSystem-dispatch.m" $PROBE_LIBS &&
        "$T/dispatch_activate"
}

probe_getentropy() {
    "$CLANG" $HOST -I"$PF/shared/include" -o "$T/getentropy" "$TBEHAV/shared-getentropy.c" &&
        "$T/getentropy"
}

probe_mkostemp() {
    "$CLANG" $HOST -I"$PF/shared/include" -o "$T/mkostemp" "$TBEHAV/shared-mkostemp.c" &&
        "$T/mkostemp"
}

probe_atcalls() {
    "$CLANG" $HOST -I"$PF/shared/include" -o "$T/atcalls" "$TBEHAV/shared-atcalls.c" \
        "$PF/shared/atcalls.c" "$PF/shared/pthread_chdir.c" &&
        "$T/atcalls"
}

probe_clonefile() {
    "$CLANG" $HOST -I"$PF/shared/include" -o "$T/clonefile" "$TBEHAV/shared-clonefile.c" \
        "$PF/shared/clonefile.c" "$PF/shared/atcalls.c" "$PF/shared/statxx.c" "$PF/shared/pthread_chdir.c" &&
        "$T/clonefile"
}

probe_pthread_qos() {
    "$CLANG" $HOST -I"$PF/shared/include" -o "$T/pthread_qos" "$TBEHAV/shared-pthread-qos.c" "$PF/shared/pthread_qos.c" &&
        "$T/pthread_qos"
}

probe_pthread_stack() {
    "$CLANG" $HOST -I"$PF/shared/include" -o "$T/pthread_stack" "$TBEHAV/shared-pthread-stack.c" "$PF/shared/pthread_stack.c" &&
        "$T/pthread_stack"
}

probe_notify_tokens() {
    "$CLANG" $HOST $INC -fblocks -o "$T/notify_tokens" "$TBEHAV/libSystem-notify.c" $PROBE_LIBS &&
        "$T/notify_tokens"
}

probe_user_dir_suffix() {
    "$CLANG" $MODERN $INC -o "$T/user_dir_suffix" "$TBEHAV/libSystem-dirhelper.c" $PROBE_LIBS &&
        "$T/user_dir_suffix"
}

probe_sectask_identity() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/sectask_identity" "$TBEHAV/Security-sectask.m" $PROBE_LIBS &&
        "$T/sectask_identity"
}

probe_trust_serialize() {
    "$CLANG" $MODERN $INC -Wno-deprecated-declarations -o "$T/trust_serialize" "$TBEHAV/Security-trust-serialize.c" $PROBE_LIBS &&
        "$T/trust_serialize"
}

probe_trust_state_lifetime() {
    "$CLANG" $MODERN $INC -Wno-deprecated-declarations -o "$T/trust_state_lifetime" "$TBEHAV/Security-trust-state-lifetime.c" $PROBE_LIBS &&
        MallocScribble=1 "$T/trust_state_lifetime"
}

probe_key_public_half() {
    "$CLANG" $MODERN $INC -I"$REPO/AquaWebKitSupport/deps/build/include" -o "$T/key_public_half" "$TBEHAV/Security-key-public-half.c" $PROBE_LIBS &&
        "$T/key_public_half"
}

probe_ec_public_point() {
    "$CLANG" $MODERN $INC -o "$T/ec_public_point" "$TBEHAV/libcommonCrypto-ec-public-point.c" $PROBE_LIBS &&
        "$T/ec_public_point"
}

probe_gcrypt_ec_public_point() {
    "$CLANG" $MODERN $INC -I"$REPO/AquaWebKitSupport/deps/build/include" -o "$T/gcrypt_ec_public_point" "$TBEHAV/libgcrypt-ec-public-point.c" \
        "$REPO/AquaWebKitSupport/deps/build/lib/libgcrypt.a" "$REPO/AquaWebKitSupport/deps/build/lib/libgpg-error.a" $PROBE_LIBS &&
        "$T/gcrypt_ec_public_point"
}

probe_public_suffix() {
    "$CLANG" $MODERN $INC -I"$PF/c" -o "$T/public_suffix" "$TBEHAV/CFNetwork-public-suffix.c" $PROBE_LIBS &&
        "$T/public_suffix"
}

probe_timebase() {
    "$CLANG" $MODERN $INC -o "$T/timebase" "$TBEHAV/libSystem-timebase.c" $PROBE_LIBS &&
        "$T/timebase"
}

probe_atexit() {
    "$CLANG" $MODERN $INC -DWK_ATEXIT_BUNDLE -bundle -o "$T/atexit_bundle" "$TBEHAV/libSystem-atexit.c" &&
        "$CLANG" $MODERN $INC -o "$T/atexit" "$TBEHAV/libSystem-atexit.c" $PROBE_LIBS &&
        "$T/atexit" "$T/atexit_bundle"
}

probe_os_transaction() {
    "$CLANG" $MODERN $INC -o "$T/os_transaction" "$TBEHAV/libSystem-os-transaction.c" $PROBE_LIBS &&
        "$T/os_transaction"
}

probe_color_timebase() {
    "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new \
        -o "$T/color_timebase" "$TBEHAV/CoreMedia-color-timebase.c" \
        $PROBE_LIBS -framework CoreMedia -framework CoreVideo &&
        "$T/color_timebase"
}

probe_memory_entry_data_addr() {
    "$CLANG" $MODERN $INC -o "$T/memory_entry_data_addr" "$TBEHAV/mach-memory-entry-data-addr.c" $PROBE_LIBS &&
        "$T/memory_entry_data_addr"
}

probe_task_vm_info() {
    "$CLANG" $MODERN $INC -o "$T/task_vm_info" "$TBEHAV/libSystem-task-vm-info.c" $PROBE_LIBS &&
        "$T/task_vm_info"
}

probe_thread_extended_info() {
    "$CLANG" $MODERN $INC -o "$T/thread_extended_info" "$TBEHAV/libSystem-thread-extended-info.c" $PROBE_LIBS &&
        "$T/thread_extended_info"
}

probe_unfair_lock() {
    "$CLANG" $MODERN $INC -Wno-unguarded-availability-new -o "$T/unfair_lock" "$TBEHAV/libSystem-unfair-lock.c" $PROBE_LIBS &&
        "$T/unfair_lock"
}

probe_stroke_line_segments() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/stroke_line_segments" "$TBEHAV/CoreGraphics-stroke-line-segments.c" \
        $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/stroke_line_segments"
}

probe_ax_client_identification() {
    "$CLANG" $MODERN $INC -dynamiclib -DWK_PROBE_SIDE_A -o "$T/ax_client_side_a.dylib" "$TBEHAV/ApplicationServices-client-identification.c" $PROBE_LIBS &&
        "$CLANG" $MODERN $INC -dynamiclib -DWK_PROBE_SIDE_B -o "$T/ax_client_side_b.dylib" "$TBEHAV/ApplicationServices-client-identification.c" $PROBE_LIBS &&
        "$CLANG" $MODERN $INC -o "$T/ax_client_identification" "$TBEHAV/ApplicationServices-client-identification.c" &&
        "$T/ax_client_identification" "$T/ax_client_side_a.dylib" "$T/ax_client_side_b.dylib"
}

probe_cg_iosurface_image_colorspace() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -dynamiclib -DWK_PROBE_SIDE_A -o "$T/cg_iosurface_side_a.dylib" \
        "$TBEHAV/CoreGraphics-iosurface-image-colorspace.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$CLANG" $MODERN $INC -Wno-four-char-constants -dynamiclib -DWK_PROBE_SIDE_B -o "$T/cg_iosurface_side_b.dylib" \
            "$TBEHAV/CoreGraphics-iosurface-image-colorspace.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/cg_iosurface_image_colorspace" \
            "$TBEHAV/CoreGraphics-iosurface-image-colorspace.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/cg_iosurface_image_colorspace" "$T/cg_iosurface_side_a.dylib" "$T/cg_iosurface_side_b.dylib"
}

probe_cg_iosurface_image_matching() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/cg_iosurface_image_matching" \
        "$TBEHAV/CoreGraphics-iosurface-image-matching.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/cg_iosurface_image_matching" "$REPO/Source/ThirdParty/skia/resources/icc_profiles/srgb_lab_pcs.icc"
}

probe_cg_gradient_dither_space() {
    "$CLANG" $MODERN $INC -o "$T/cg_gradient_dither_space" \
        "$TBEHAV/CoreGraphics-gradient-dither-space.c" $PROBE_LIBS -framework CoreGraphics &&
        "$T/cg_gradient_dither_space"
}

probe_cg_linear_srgb() {
    "$CLANG" $MODERN $INC -o "$T/cg_linear_srgb" \
        "$TBEHAV/CoreGraphics-linear-srgb.c" $PROBE_LIBS -framework CoreGraphics &&
        "$T/cg_linear_srgb"
}

probe_accelerate_converter_ramp() {
    "$CLANG" $HOST -I"$PF/c" -o "$T/accelerate_converter_ramp" "$TBEHAV/Accelerate-converter-ramp.c" \
        "$PF/methods/Accelerate.m" "$PF/shared/wk_symbols.c" -framework ApplicationServices -framework Accelerate &&
        "$CLANG" $HOST -o "$T/accelerate_converter_ramp_without_initializer" "$TBEHAV/Accelerate-converter-ramp.c" \
            -framework ApplicationServices -framework Accelerate &&
        "$T/accelerate_converter_ramp" && "$T/accelerate_converter_ramp_without_initializer" --without-initializer
}

probe_accelerate_converter_table_cache() {
    "$CLANG" $HOST -o "$T/accelerate_converter_table_cache" "$TBEHAV/Accelerate-converter-table-cache.c" \
        $PROBE_LIBS -framework ApplicationServices -framework Accelerate &&
        "$CLANG" $HOST -o "$T/accelerate_converter_table_cache_without_polyfill" "$TBEHAV/Accelerate-converter-table-cache.c" \
            -framework ApplicationServices -framework Accelerate &&
        "$T/accelerate_converter_table_cache" && "$T/accelerate_converter_table_cache_without_polyfill" --without-polyfill
}

probe_iokit_hid_seized_open() {
    "$CLANG" $HOST -o "$T/iokit_hid_seized_open" "$TBEHAV/IOKit-hid-seized-open.c" $PROBE_LIBS -framework IOKit &&
        "$CLANG" $HOST -o "$T/iokit_hid_seized_open_without_polyfill" "$TBEHAV/IOKit-hid-seized-open.c" \
            -framework IOKit -framework CoreFoundation &&
        "$T/iokit_hid_seized_open" && "$T/iokit_hid_seized_open_without_polyfill" --without-polyfill
}

probe_cg_radial_coinciding() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/cg_radial_coinciding" \
        "$TBEHAV/CoreGraphics-radial-coinciding.m" $PROBE_LIBS -framework Cocoa -framework QuartzCore &&
        "$T/cg_radial_coinciding"
}

probe_cg_focus_ring() {
    "$CLANG" $MODERN $INC -fno-objc-arc -Wno-four-char-constants -o "$T/cg_focus_ring" \
        "$TBEHAV/CoreGraphics-focus-ring.m" $PROBE_LIBS -framework Cocoa -framework QuartzCore &&
        "$T/cg_focus_ring"
}
probe_cg_focus_ring_cell_mask() {
    prepare_method_objects AppKit &&
        "$CLANG" $MODERN $INC -fno-objc-arc -Wno-four-char-constants -o "$T/cg_focus_ring_cell_mask" "$TBEHAV/CoreGraphics-focus-ring-cell-mask.m" \
            "$OBJ/methods/AppKit.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework Cocoa -framework IOSurface -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/cg_focus_ring_cell_mask"
}
probe_cg_radial_iosurface() {
    "$CLANG" $MODERN $INC -fno-objc-arc -Wno-four-char-constants -o "$T/cg_radial_iosurface" \
        "$TBEHAV/CoreGraphics-radial-iosurface.m" $PROBE_LIBS -framework Cocoa -framework QuartzCore &&
        "$T/cg_radial_iosurface"
}

probe_cg_blend_read_back() {
    "$CLANG" $MODERN $INC -fno-objc-arc -Wno-four-char-constants -o "$T/cg_blend_read_back" \
        "$TBEHAV/CoreGraphics-blend-read-back.m" $PROBE_LIBS -framework Cocoa -framework QuartzCore &&
        "$T/cg_blend_read_back"
}

probe_cg_layer_context_colorspace() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/cg_layer_context_colorspace" \
        "$TBEHAV/CoreGraphics-layer-context-colorspace.m" $PROBE_LIBS -framework Cocoa -framework QuartzCore &&
        "$T/cg_layer_context_colorspace"
}

probe_task_metrics_relay() {
    build_selref_object &&
        "$CLANGXX" -c $MODERN $INC -fobjc-arc -DWK_POLYFILL_UNIT=task_metrics -o "$OBJ/methods/task_metrics.o" "$PF/webkit/task_metrics.mm" &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/task_metrics_relay" "$TBEHAV/Foundation-task-metrics-relay.m" \
            "$OBJ/methods/task_metrics.o" "$OBJ/mech/wk_selref_scope.o" -Wl,-force_load,"$OUT/libwk_marker.a" \
            "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/task_metrics_relay"
}

probe_selref_alias_dispatch() {
    build_selref_object &&
        "$CLANGXX" $MODERN $INC -x objective-c++ -fno-objc-arc -DWK_POLYFILL_UNIT=selref_alias_dispatch -o "$T/selref_alias_dispatch" \
            "$POLY/tests/mechanism/wk_selref_alias_dispatch.m" -x none "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" $PROBE_LIBS &&
        "$T/selref_alias_dispatch"
}

probe_selref_dlopen() {
    build_selref_object &&
        "$CLANG" $MODERN $INC -dynamiclib -o "$T/selref_dlopen_fixture.dylib" "$POLY/tests/mechanism/wk_selref_dlopen_fixture.m" -lobjc &&
        "$CLANG" $MODERN $INC -fno-objc-arc -DWK_POLYFILL_UNIT=selref_dlopen -o "$T/selref_dlopen" "$POLY/tests/mechanism/wk_selref_dlopen.m" \
            "$OBJ/mech/wk_selref_scope.o" -Wl,-force_load,"$OUT/libwk_marker.a" $PROBE_LIBS &&
        "$T/selref_dlopen" "$T/selref_dlopen_fixture.dylib"
}

probe_selref_dlopen_category() {
    build_selref_object &&
        "$CLANG" $MODERN $INC -fno-objc-arc -DWK_POLYFILL_UNIT=selref_dlopen_category -o "$T/selref_dlopen_category" "$POLY/tests/mechanism/wk_selref_dlopen_category.m" \
            "$OBJ/mech/wk_selref_scope.o" -Wl,-force_load,"$OUT/libwk_marker.a" $PROBE_LIBS &&
        "$CLANG" $MODERN $INC -bundle -bundle_loader "$T/selref_dlopen_category" \
            -o "$T/selref_dlopen_category_fixture.bundle" "$POLY/tests/mechanism/wk_selref_dlopen_category_fixture.m" \
            -Wl,-force_load,"$OUT/libwk_marker.a" -lobjc &&
        "$T/selref_dlopen_category" "$T/selref_dlopen_category_fixture.bundle"
}

probe_coreimage_builtins() {
    prepare_method_objects CoreImage &&
        "$CLANG" $MODERN $INC -fno-objc-arc -Wno-four-char-constants -o "$T/coreimage_builtins" "$TBEHAV/CoreImage-builtins.m" \
            "$OBJ/methods/CoreImage.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework QuartzCore -framework Foundation -framework AppKit -framework IOSurface "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/coreimage_builtins"
}

probe_cg_live_image() {
    "$CLANG" $MODERN $INC -o "$T/cg_live_image" \
        "$TBEHAV/CoreGraphics-live-image.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/cg_live_image"
}

probe_cg_iosurface_image_reference() {
    "$CLANG" $MODERN $INC -o "$T/cg_iosurface_image_reference" \
        "$TBEHAV/CoreGraphics-iosurface-image-reference.c" $PROBE_LIBS -framework IOSurface &&
        "$T/cg_iosurface_image_reference"
}

probe_cg_iosurface_source_rewrite() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/cg_iosurface_source_rewrite" \
        "$TBEHAV/CoreGraphics-iosurface-source-rewrite.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/cg_iosurface_source_rewrite"
}

probe_cg_iosurface_source_rewrite_layer() {
    "$CLANG" $MODERN $INC -fno-objc-arc -Wno-four-char-constants -o "$T/cg_iosurface_source_rewrite_layer" \
        "$TBEHAV/CoreGraphics-iosurface-source-rewrite-layer.m" $PROBE_LIBS -framework Cocoa -framework QuartzCore -framework IOSurface &&
        "$T/cg_iosurface_source_rewrite_layer"
}

probe_cg_iosurface_context_image_draw() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/cg_iosurface_context_image_draw" \
        "$TBEHAV/CoreGraphics-iosurface-context-image-draw.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface -framework OpenGL &&
        "$T/cg_iosurface_context_image_draw"
}

probe_cg_hsl_blend() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/cg_hsl_blend" \
        "$TBEHAV/CoreGraphics-hsl-blend.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/cg_hsl_blend"
}

probe_cg_hsl_window() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/cg_hsl_window" \
        "$TBEHAV/CoreGraphics-hsl-window.m" $PROBE_LIBS -framework Cocoa &&
        "$T/cg_hsl_window" titled && "$T/cg_hsl_window" borderless
}

probe_cg_iosurface_premultiplied_sanitize() {
    "$CLANG" $MODERN $INC -Wno-four-char-constants -o "$T/cg_iosurface_premultiplied_sanitize" \
        "$TBEHAV/CoreGraphics-iosurface-premultiplied-sanitize.c" $PROBE_LIBS -framework CoreGraphics -framework IOSurface &&
        "$T/cg_iosurface_premultiplied_sanitize"
}

probe_rsabssa() {
    build_method_object CryptoKitPrivate &&
        "$CLANG" $MODERN $INC -I"$REPO/AquaWebKitSupport/deps/build/include" -fno-objc-arc -o "$T/rsabssa" \
            "$TBEHAV/CryptoKitPrivate-rsabssa.m" "$OBJ/methods/CryptoKitPrivate.o" $PROBE_LIBS &&
        "$T/rsabssa"
}

probe_accessibility_absent_framework() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/accessibility_absent_framework" "$TBEHAV/Accessibility-absent-framework.m" \
        -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/accessibility_absent_framework"
}

probe_link_presentation_absent_framework() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/link_presentation_absent_framework" "$TBEHAV/LinkPresentation-absent-framework.m" \
        -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/link_presentation_absent_framework"
}

probe_item_provider() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/item_provider" "$TBEHAV/Foundation-item-provider.m" \
        -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/item_provider"
}

probe_samesite() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/samesite" "$TBEHAV/CFNetwork-samesite.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/samesite"
}

probe_suggested_filename() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/suggested_filename" "$TBEHAV/Foundation-suggested-filename.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/suggested_filename"
}

probe_protocol_class() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/protocol_class" "$TBEHAV/Foundation-protocol-class.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/protocol_class"
}

probe_backup_exclusion() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/backup_exclusion" "$TBEHAV/Foundation-backup-exclusion.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/backup_exclusion"
}

probe_cookie_notifications() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/cookie_notifications" "$TBEHAV/CFNetwork-cookie-notifications.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/cookie_notifications"
}

probe_cookie_foreign_changes() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/cookie_foreign_changes" "$TBEHAV/CFNetwork-cookie-foreign-changes.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/cookie_foreign_changes"
}

probe_shared_cookie_jar() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/shared_cookie_jar" "$TBEHAV/CFNetwork-shared-cookie-jar.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/shared_cookie_jar"
}

probe_cookie_change_churn() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/cookie_change_churn" "$TBEHAV/CFNetwork-cookie-change-churn.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/cookie_change_churn" ${WK_COOKIE_CHURN_ROUNDS:-20} ${WK_COOKIE_CHURN_MODE:-}
}

probe_private_storage_session() {
    prepare_method_objects Foundation &&
    "$CLANG" $MODERN $INC -fno-objc-arc -dynamiclib -DWK_PROBE_SECOND_IMAGE -o "$T/private_storage_session_image.dylib" \
        "$TBEHAV/CFNetwork-private-storage-session.m" $PROBE_LIBS &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/private_storage_session" "$TBEHAV/CFNetwork-private-storage-session.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/private_storage_session" "$T/private_storage_session_image.dylib"
}

probe_session_invalidation() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/session_invalidation" "$TBEHAV/CFNetwork-session-invalidation.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/session_invalidation"
}

probe_skip_preferred_client_certificate_lookup() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/skip_preferred_client_certificate_lookup" "$TBEHAV/CFNetwork-skip-preferred-client-certificate-lookup.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/skip_preferred_client_certificate_lookup"
}

probe_dd_secure_coding() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/dd_secure_coding" "$TBEHAV/DataDetectors-secure-coding.m" \
        -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS && "$T/dd_secure_coding"
}

probe_dd_mac_action() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/dd_mac_action" "$TBEHAV/DataDetectors-mac-action.m" \
        -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS && "$T/dd_mac_action"
}

probe_dd_result_categories() {
    "$CLANG" $MODERN $INC -o "$T/dd_result_categories" "$TBEHAV/DataDetectors-result-categories.c" \
        $PROBE_LIBS && "$T/dd_result_categories"
}

probe_dd_highlight_scale() {
    "$CLANG" $MODERN $INC -o "$T/dd_highlight_scale" "$TBEHAV/DataDetectors-highlight-scale.c" \
        -framework AppKit $PROBE_LIBS && "$T/dd_highlight_scale"
}

probe_keyed_coding() {
    prepare_method_objects FoundationCoding &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/keyed_coding" "$TBEHAV/Foundation-keyed-coding.m" \
            "$OBJ/methods/FoundationCoding.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" $PROBE_LIBS &&
        "$T/keyed_coding"
}

probe_strict_inline_values() {
    prepare_method_objects FoundationCoding &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/strict_inline_values" "$TBEHAV/Foundation-strict-inline-values.m" \
            "$OBJ/methods/FoundationCoding.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" $PROBE_LIBS &&
        "$T/strict_inline_values"
}

probe_url_response_coding() {
    prepare_method_objects FoundationCoding &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/url_response_coding" "$TBEHAV/Foundation-url-response-coding.m" \
            "$OBJ/methods/FoundationCoding.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" $PROBE_LIBS &&
        "$T/url_response_coding"
}

probe_secure_coding() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/secure_coding" "$TBEHAV/Foundation-secure-coding.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/secure_coding"
}

probe_url_request_coding() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/url_request_coding" "$TBEHAV/Foundation-url-request-coding.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/url_request_coding"
}

probe_dictionary_subscript() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN -fno-objc-arc -DHOST_CALLER -dynamiclib \
            -o "$T/dictionary_subscript_host.dylib" "$TBEHAV/Foundation-dictionary-subscript.m" \
            -framework Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -Wno-nonnull \
            -o "$T/dictionary_subscript" "$TBEHAV/Foundation-dictionary-subscript.m" \
            "$T/dictionary_subscript_host.dylib" "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/dictionary_subscript"
}

probe_url_request_attribution() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/url_request_attribution" "$TBEHAV/Foundation-url-request-attribution.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/url_request_attribution"
}

probe_url_data_representation() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/url_data_representation" "$TBEHAV/Foundation-url-data-representation.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/url_data_representation"
}

probe_promised_item_values() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/promised_item_values" "$TBEHAV/Foundation-promised-item-values.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/promised_item_values"
}

probe_relative_file_url() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/relative_file_url" "$TBEHAV/Foundation-relative-file-url.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/relative_file_url"
}

probe_language_minimization() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/language_minimization" "$TBEHAV/Foundation-language-minimization.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" $ICU_LIBS \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/language_minimization"
}

probe_volatile_domain() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/volatile_domain" "$TBEHAV/Foundation-volatile-domain.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/volatile_domain"
}

probe_avf_display_color() {
    "$CLANG" $HOST -fno-objc-arc -I"$PF/methods" -I"$PF/c" -o "$T/avf_display_color" "$TBEHAV/AVFoundation-display-color.m" \
        "$PF/methods/Accelerate.m" "$PF/shared/wk_symbols.c" -framework Cocoa -framework QuartzCore -framework CoreMedia -framework CoreVideo -framework Accelerate &&
        "$T/avf_display_color"
}

probe_avf_resource_loader_drain() {
    prepare_method_objects AVFoundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/avf_resource_loader_drain" "$TBEHAV/AVFoundation-resource-loader-drain.m" \
            "$OBJ/methods/AVFoundation.o" "$OBJ/mech/wk_selref_scope.o" "$PF/methods/Accelerate.m" -I"$PF/c" -framework Accelerate \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AVFoundation -framework CoreMedia -framework AppKit -framework Foundation \
            -framework CoreServices -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/avf_resource_loader_drain" "$REPO/LayoutTests/webaudio/resources/media/24bit-44khz.wav"
}

probe_avf_display_color_kvo() {
    prepare_method_objects AVFoundation &&
        "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -fno-objc-arc -o "$T/avf_display_color_kvo" "$TBEHAV/AVFoundation-display-color-kvo.m" \
            "$OBJ/methods/AVFoundation.o" "$OBJ/mech/wk_selref_scope.o" "$PF/methods/Accelerate.m" -I"$PF/c" -framework Accelerate \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AVFoundation -framework CoreMedia -framework AppKit -framework Foundation \
            -framework CoreServices -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/avf_display_color_kvo"
}

probe_avf_display_layer_layout() {
    prepare_method_objects AVFoundation &&
        "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -fno-objc-arc -o "$T/avf_display_layer_layout" "$TBEHAV/AVFoundation-display-layer-layout.m" \
            "$OBJ/methods/AVFoundation.o" "$OBJ/mech/wk_selref_scope.o" "$PF/methods/Accelerate.m" -I"$PF/c" -framework Accelerate \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework QuartzCore -framework AppKit -framework Foundation \
            -framework CoreServices -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/avf_display_layer_layout"
}

probe_avf_display_layer_transaction() {
    prepare_method_objects AVFoundation &&
        "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -fno-objc-arc -o "$T/avf_display_layer_transaction" "$TBEHAV/AVFoundation-display-layer-transaction.m" \
            "$OBJ/methods/AVFoundation.o" "$OBJ/mech/wk_selref_scope.o" "$PF/methods/Accelerate.m" -I"$PF/c" -framework Accelerate \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework QuartzCore -framework AppKit -framework Foundation \
            -framework CoreServices -Wl,-rpath,"$OUT" "$OUT/libpolyfill_classes.dylib" $PROBE_LIBS &&
        "$T/avf_display_layer_transaction"
}

probe_constant_packet_input() {
    "$CLANG" $MODERN $INC -o "$T/constant_packet_input" "$TBEHAV/AudioToolbox-constant-packet-input.c" \
        $PROBE_LIBS -framework AudioToolbox -framework AudioUnit &&
        "$T/constant_packet_input"
}

probe_delay_mode_excess_input() {
    "$CLANG" $MODERN $INC -o "$T/delay_mode_excess_input" "$TBEHAV/AudioToolbox-delay-mode-excess-input.c" \
        $PROBE_LIBS -framework AudioToolbox -framework AudioUnit &&
        "$T/delay_mode_excess_input"
}

probe_optical_size() {
    "$CLANG" $MODERN $INC -o "$T/optical_size" "$TBEHAV/CoreText-optical-size.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/optical_size"
}

probe_face_selection() {
    "$CLANG" $MODERN $INC -o "$T/face_selection" "$TBEHAV/CoreText-face-selection.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/face_selection"
}

probe_display_p3_profile() {
    "$CLANG" $MODERN $INC -I"$REPO/AquaWebKitSupport/deps/build/include" \
        -Wno-unguarded-availability -Wno-unguarded-availability-new -o "$T/display_p3_profile" "$TBEHAV/CoreGraphics-display-p3-profile.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO &&
        "$T/display_p3_profile" "$REPO/LayoutTests/imported/w3c/web-platform-tests/html/canvas/element/manual/wide-gamut-canvas/resources/Display-P3-FF0000FF.png"
}

probe_pq_profile() {
    "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -o "$T/pq_profile" "$TBEHAV/CoreGraphics-pq-profile.c" $PROBE_LIBS &&
        "$T/pq_profile"
}

probe_icc_matrix_shaper() {
    "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -o "$T/icc_matrix_shaper" "$TBEHAV/CoreGraphics-icc-matrix-shaper.c" $PROBE_LIBS &&
        "$T/icc_matrix_shaper"
}

probe_named_color_spaces() {
    "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -o "$T/named_color_spaces" "$TBEHAV/CoreGraphics-named-spaces.c" $PROBE_LIBS &&
        "$T/named_color_spaces"
}

probe_hdr_gainmap() {
    "$CLANG" $MODERN $INC -Wno-unguarded-availability -Wno-unguarded-availability-new -fno-objc-arc -o "$T/hdr_gainmap" "$TBEHAV/ImageIO-hdr-gainmap.m" $PROBE_LIBS \
        -framework CoreVideo -framework ImageIO &&
        "$T/hdr_gainmap" "$REPO/LayoutTests/fast/images/resources/gainmap-red-green-1920x1920.jpg"
}

probe_cmyk_row_mask() {
    local resources="$REPO/LayoutTests/imported/w3c/web-platform-tests/html/canvas/element/manual/wide-gamut-canvas/resources"
    "$CLANG" $MODERN $INC -I"$REPO/AquaWebKitSupport/deps/build/include" \
        -o "$T/cmyk_row_mask" "$TBEHAV/CoreGraphics-cmyk-row-mask.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO &&
        "$T/cmyk_row_mask" "$resources/Display-P3-FF0000FF.png" \
            "$resources/Generic-CMYK-FF000000.jpg" "$resources/Generic-CMYK-BE000000.jpg"
}

probe_encode_cadence() {
    "$CLANG" $MODERN $INC -Wno-unused-function -o "$T/encode_cadence" "$TBEHAV/VideoToolbox-encode-cadence.c" $PROBE_LIBS \
        -framework VideoToolbox -framework CoreVideo &&
        "$T/encode_cadence"
}

probe_decode_colour_description() {
    "$CLANG" $MODERN $INC -o "$T/decode_colour_description" "$TBEHAV/VideoToolbox-decode-colour-description.c" $PROBE_LIBS \
        -framework VideoToolbox -framework CoreVideo &&
        "$T/decode_colour_description"
}

probe_decode_error_contract() {
    "$CLANG" $MODERN $INC -o "$T/decode_error_contract" "$TBEHAV/VideoToolbox-decode-error-contract.c" $PROBE_LIBS \
        -framework VideoToolbox -framework CoreVideo &&
        "$T/decode_error_contract"
}

probe_force_key_frame() {
    "$CLANG" $MODERN $INC -o "$T/force_key_frame" "$TBEHAV/VideoToolbox-force-key-frame.c" $PROBE_LIBS \
        -framework VideoToolbox -framework CoreVideo &&
        "$T/force_key_frame"
}

probe_encode_low_latency() {
    "$CLANG" $MODERN $INC -o "$T/encode_low_latency" "$TBEHAV/VideoToolbox-low-latency.c" $PROBE_LIBS \
        -framework VideoToolbox -framework CoreVideo &&
        "$T/encode_low_latency"
}

probe_pixel_buffer_conformer() {
    "$CLANG" $MODERN $INC -o "$T/pixel_buffer_conformer" "$TBEHAV/VideoToolbox-conformer.c" $PROBE_LIBS \
        -framework VideoToolbox -framework CoreVideo &&
        "$T/pixel_buffer_conformer"
}

probe_h264_parameter_sets() {
    "$CLANG" $MODERN $INC -o "$T/h264_parameter_sets" "$TBEHAV/CoreMedia-h264-parameter-sets.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO -framework VideoToolbox -framework CoreVideo &&
        "$T/h264_parameter_sets"
}

probe_font_collections() {
    "$CLANG" $MODERN $INC -o "$T/font_collections" "$TBEHAV/CoreText-font-collections.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO &&
        "$T/font_collections" "$REPO/LayoutTests"
}

probe_colr_filled_paths() {
    "$CLANG" $MODERN $INC -o "$T/colr_filled_paths" "$TBEHAV/CoreText-colr-filled-paths.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO &&
        "$T/colr_filled_paths" "$REPO/LayoutTests/fast/text/resources/Ahem-COLR.ttf"
}

probe_color_glyph_fill_alpha() {
    "$CLANG" $MODERN $INC -o "$T/color_glyph_fill_alpha" "$TBEHAV/CoreText-color-glyph-fill-alpha.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO &&
        "$T/color_glyph_fill_alpha" "$REPO/LayoutTests/http/tests/canvas/color-fonts/resources/Ahem-sbix.ttf" \
            "$REPO/LayoutTests/fast/text/resources/Ahem-COLR.ttf"
}

probe_font_provenance() {
    "$CLANG" $MODERN $INC -o "$T/font_provenance" "$TBEHAV/CoreText-font-provenance.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/font_provenance"
}

probe_font_data_descriptors() {
    "$CLANG" $MODERN $INC -o "$T/font_data_descriptors" "$TBEHAV/CoreText-font-data-descriptors.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/font_data_descriptors" "$REPO/LayoutTests/resources/Ahem.otf" "$REPO/LayoutTests/resources/Ahem.ttf" \
            /Library/Fonts/Skia.ttf
}

probe_woff_container_length() {
    "$CLANG" $MODERN $INC -o "$T/woff_container_length" "$TBEHAV/CoreText-woff-container-length.c" $PROBE_LIBS &&
        "$T/woff_container_length" "$REPO/LayoutTests/resources/Ahem.woff"
}

probe_feature_clear() {
    "$CLANG" $MODERN $INC -o "$T/feature_clear" "$TBEHAV/CoreText-feature-clear.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/feature_clear"
}

probe_descriptor_options() {
    "$CLANG" $MODERN $INC -o "$T/descriptor_options" "$TBEHAV/CoreText-descriptor-options.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/descriptor_options"
}

probe_descriptor_traits() {
    "$CLANG" $MODERN $INC -o "$T/descriptor_traits" "$TBEHAV/CoreText-descriptor-traits.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/descriptor_traits"
}

probe_sbix_bitmap_placement() {
    "$CLANG" $MODERN $INC -o "$T/sbix_bitmap_placement" "$TBEHAV/CoreText-sbix-bitmap-placement.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO -lc++ &&
        "$T/sbix_bitmap_placement" &&
    "$CLANG" $MODERN $INC -o "$T/color_font_matrix" "$TBEHAV/CoreText-color-font-matrix.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework ImageIO -lc++ &&
        "$T/color_font_matrix" "$REPO/LayoutTests/http/tests/canvas/color-fonts/resources/Ahem-sbix.ttf" \
            "$REPO/LayoutTests/fast/text/resources/Ahem-COLR.ttf"
}

probe_typo_metrics() {
    "$CLANG" $MODERN $INC -o "$T/typo_metrics" "$TBEHAV/CoreText-typo-metrics.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/typo_metrics" "$REPO/LayoutTests/imported/w3c/web-platform-tests/fonts/CanvasTest.ttf"
}

probe_font_heights() {
    mkdir -p "$T/font-height-fixtures" &&
        "$REPO/AquaWebKitSupport/toolchain/build/python3/bin/python3" "$TBEHAV/CoreText-font-heights-fixtures.py" \
            "$T/font-height-fixtures" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/support/fonts/RobotoExtremo-VF.subset.ttf" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/resources/avar/rvrnTest[opsz,wdth,wght].ttf" &&
        "$CLANG" $MODERN $INC -I"$PF/c" -o "$T/font_heights" "$TBEHAV/CoreText-font-heights.c" $PROBE_LIBS \
            -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/font_heights" "$T/font-height-fixtures" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/resources/avar/rvrnTestAvar1[opsz,wdth,wght].ttf" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/resources/avar/rvrnTestAvar2[opsz,wdth,wght].ttf"
}

probe_variable_font_tables() {
    "$CLANGXX" $MODERN -std=c++17 -nostdinc++ -isystem "$SDK/usr/include/c++/v1" \
        "$TBEHAV/CoreText-variable-font-tables.cpp" -nostdlib++ \
        "$REPO/AquaWebKitSupport/deps/build/lib/libc++.1.dylib" \
        "$REPO/AquaWebKitSupport/deps/build/lib/libc++abi.1.dylib" \
        -Wl,-rpath,"$REPO/AquaWebKitSupport/deps/build/lib" -framework CoreFoundation \
        -o "$T/variable_font_tables" &&
        "$T/variable_font_tables"
}

probe_feature_settings_order() {
    "$CLANG" $MODERN $INC -o "$T/feature_settings_order" "$TBEHAV/CoreText-feature-settings-order.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/feature_settings_order" "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/support/fonts/FontWithFancyFeatures.otf"
}

probe_opentype_only_features() {
    "$CLANG" $MODERN $INC -o "$T/opentype_only_features" "$TBEHAV/CoreText-opentype-only-features.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/opentype_only_features" "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/support/fonts/FontWithFancyFeatures.otf" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/support/fonts/gsubtest-lookup3.otf" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/variations/resources/Inter.var.subset.ttf"
}

probe_variation_axes() {
    "$CLANG" $MODERN $INC -o "$T/variation_axes" "$TBEHAV/CoreText-variation-axes.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        MallocScribble=1 "$T/variation_axes"
}

probe_installed_variable_fonts() {
    "$CLANG" $MODERN $INC -o "$T/installed_variable_fonts" "$TBEHAV/CoreText-installed-variable-fonts.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        MallocScribble=1 "$T/installed_variable_fonts" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/variations/resources/Inter.var.subset.ttf" \
            "$REPO/LayoutTests/fast/text/variations/resources/Amstelvar/Amstelvar-Roman-VF104.ttf" \
            "$REPO/LayoutTests/resources/Ahem.ttf" "$T"
}

probe_variation_axes_from_data() {
    "$CLANG" $MODERN $INC -o "$T/variation_axes_from_data" "$TBEHAV/CoreText-variation-axes-from-data.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/variation_axes_from_data" \
            "$REPO/LayoutTests/imported/w3c/web-platform-tests/css/css-fonts/matching/resources/variabletest_matching.ttf" /Library/Fonts/Skia.ttf
}

probe_path_glyph_range() {
    "$CLANG" $MODERN $INC -o "$T/path_glyph_range" "$TBEHAV/CoreText-path-glyph-range.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/path_glyph_range"
}

probe_sbix_sanitizer() {
    "$CLANG" $MODERN $INC -o "$T/sbix_sanitizer" "$TBEHAV/CoreText-sbix-sanitizer.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -lc++ &&
        "$T/sbix_sanitizer"
}

probe_aat_validators() {
    "$CLANGXX" $MODERN $INC -I"$PF/c" -std=c++17 -o "$T/aat_validators" "$TBEHAV/CoreText-aat-validators.cpp" \
        $PROBE_LIBS -lc++ &&
        "$T/aat_validators"
}

probe_aat_dispatch() {
    "$CLANG" $MODERN $INC -I"$PF/c" -o "$T/aat_dispatch" "$TBEHAV/CoreText-aat-dispatch.c" \
        $PROBE_LIBS -framework CoreText -framework CoreGraphics -framework ImageIO -lc++ &&
        "$T/aat_dispatch" "/Library/Fonts/AlBayan.ttf" "/Library/Fonts/Apple Chancery.ttf"
}

probe_character_clusters() {
    "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/character_clusters" "$TBEHAV/CoreFoundation-character-clusters.m" \
        $PROBE_LIBS &&
        "$T/character_clusters"
}

probe_cluster_fallback() {
    "$CLANG" $MODERN $INC -o "$T/cluster_fallback" "$TBEHAV/CoreText-cluster-fallback.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/cluster_fallback"
}

probe_run_origins() {
    "$CLANG" $MODERN $INC -o "$T/run_origins" "$TBEHAV/CoreText-run-origins.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/run_origins"
}

probe_logical_order() {
    "$CLANG" $MODERN $INC -I"$REPO/AquaWebKitSupport/deps/build/include" -o "$T/logical_order" "$TBEHAV/CoreText-logical-order.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/logical_order"
}

probe_shape_glyphs_context() {
    "$CLANG" $MODERN $INC -o "$T/shape_glyphs_context" "$TBEHAV/CoreText-shape-glyphs-character-context.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/shape_glyphs_context" "$REPO/LayoutTests/imported/w3c/web-platform-tests"
}

probe_css_family_language() {
    "$CLANG" $MODERN $INC -o "$T/css_family_language" "$TBEHAV/CoreText-css-family-language.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/css_family_language"
}

probe_cg_clip_reach() {
    "$CLANG" $MODERN $INC -o "$T/cg_clip_reach" "$TBEHAV/CoreGraphics-clip-reach.c" $PROBE_LIBS \
        -framework CoreGraphics -framework IOSurface &&
        "$T/cg_clip_reach"
}

probe_clipped_glyphs() {
    "$CLANG" $MODERN $INC -o "$T/clipped_glyphs" "$TBEHAV/CoreText-clipped-glyphs.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics -framework IOSurface &&
        "$T/clipped_glyphs"
}

probe_user_installed_matching() {
    "$CLANG" $MODERN $INC -o "$T/user_installed_matching" "$TBEHAV/CoreText-user-installed-matching.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/user_installed_matching" "$REPO/LayoutTests/resources/Ahem.ttf" "$REPO/Tools/WebKitTestRunner/fonts/FakeHelvetica-SingleExtendedCharacter.ttf"
}

probe_gpos_last_pair_set() {
    "$CLANG" $MODERN $INC -o "$T/gpos_last_pair_set" "$TBEHAV/CoreText-gpos-last-pair-set.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/gpos_last_pair_set" "$REPO/LayoutTests/imported/w3c/web-platform-tests"
}

probe_control_character_glyphs() {
    "$CLANG" $MODERN $INC -o "$T/control_character_glyphs" "$TBEHAV/CoreText-control-character-glyphs.c" $PROBE_LIBS \
        -framework CoreText -framework CoreGraphics &&
        "$T/control_character_glyphs"
}

probe_backdrop_layer() {
    "$CLANG" $HOST $INC -fno-objc-arc -o "$T/backdrop_layer" "$TBEHAV/QuartzCore-backdrop-layer.m" \
        -framework AppKit -framework QuartzCore -framework Foundation "$OUT/libpolyfill_classes.dylib" \
        $PROBE_LIBS &&
        "$T/backdrop_layer"
}

probe_calayer_hierarchy() {
    prepare_method_objects QuartzCore &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/calayer_hierarchy" "$TBEHAV/CALayer-hierarchy.m" \
            "$OBJ/methods/QuartzCore.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework QuartzCore -framework Foundation "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/calayer_hierarchy"
}

probe_singular_transform() {
    prepare_method_objects QuartzCore &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/singular_transform" "$TBEHAV/QuartzCore-singular-transform.m" \
            "$OBJ/methods/QuartzCore.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework QuartzCore -framework Foundation "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/singular_transform"
}

probe_frame_rate_range() {
    prepare_method_objects QuartzCore &&
        "$CLANG" $MODERN $INC -fno-objc-arc -Wno-unguarded-availability-new -o "$T/frame_rate_range" "$TBEHAV/QuartzCore-frame-rate-range.m" \
            "$OBJ/methods/QuartzCore.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework QuartzCore -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/frame_rate_range"
}

probe_commit_handler_transaction() {
    prepare_method_objects QuartzCore &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/commit_handler_transaction" "$TBEHAV/QuartzCore-commit-handler-transaction.m" \
            "$OBJ/methods/QuartzCore.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework QuartzCore -framework Foundation "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/commit_handler_transaction"
}

probe_commit_handler_pre_order() {
    prepare_method_objects QuartzCore &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/commit_handler_pre_order" "$TBEHAV/QuartzCore-commit-handler-pre-order.m" \
            "$OBJ/methods/QuartzCore.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework QuartzCore -framework Foundation "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/commit_handler_pre_order"
}

probe_session_credential_storage() {
    prepare_method_objects Foundation &&
        "$CLANG" $MODERN $INC -fno-objc-arc -o "$T/session_credential_storage" "$TBEHAV/Foundation-session-credential-storage.m" \
            "$OBJ/methods/Foundation.o" "$OBJ/mech/wk_selref_scope.o" \
            -Wl,-force_load,"$OUT/libwk_marker.a" "$OUT/libpolyfill.a" \
            -framework AppKit -framework Foundation -framework CoreServices "$OUT/libpolyfill_classes.dylib" \
            $PROBE_LIBS &&
        "$T/session_credential_storage"
}

probe_audiounit_max_frames() {
    "$CLANG" $HOST -Wno-deprecated-declarations $INC -o "$T/audiounit_max_frames" "$TBEHAV/AudioUnit-max-frames.c" \
        $PROBE_LIBS -framework AudioUnit -framework CoreAudio &&
        "$T/audiounit_max_frames"
}

run_probe accent_color "$@"
run_probe scrolling_axis_filter "$@"
run_probe level_indicator_direction "$@"
run_probe pasteboard_expiration "$@"
run_probe pasteboard_data_without_conversion "$@"
run_probe share_picker_popover "$@"
run_probe popover_focus "$@"
run_probe touch_bar "$@"
run_probe scrollview_insets "$@"
run_probe text_field_line_cap "$@"
run_probe color_popover_top_bar "$@"
run_probe dispatch_activate "$@"
run_probe sectask_identity "$@"
run_probe trust_serialize "$@"
run_probe trust_state_lifetime "$@"
run_probe key_public_half "$@"
run_probe ec_public_point "$@"
run_probe gcrypt_ec_public_point "$@"
run_probe timebase "$@"
run_probe atexit "$@"
run_probe os_transaction "$@"
run_probe color_timebase "$@"
run_probe clonefile "$@"
run_probe pthread_qos "$@"
run_probe pthread_stack "$@"
run_probe memory_entry_data_addr "$@"
run_probe task_vm_info "$@"
run_probe thread_extended_info "$@"
run_probe unfair_lock "$@"
run_probe stroke_line_segments "$@"
run_probe ax_client_identification "$@"
run_probe cg_iosurface_image_colorspace "$@"
run_probe cg_iosurface_image_matching "$@"
run_probe cg_iosurface_context_image_draw "$@"
run_probe cg_iosurface_source_rewrite "$@"
run_probe cg_iosurface_source_rewrite_layer "$@"
run_probe cg_hsl_blend "$@"
run_probe cg_hsl_window "$@"
run_probe cg_gradient_dither_space "$@"
run_probe cg_radial_coinciding "$@"
run_probe cg_radial_iosurface "$@"
run_probe cg_focus_ring "$@"
run_probe cg_focus_ring_cell_mask "$@"
run_probe cg_blend_read_back "$@"
run_probe cg_linear_srgb "$@"
run_probe accelerate_converter_ramp "$@"
run_probe accelerate_converter_table_cache "$@"
run_probe iokit_hid_seized_open "$@"
run_probe cg_layer_context_colorspace "$@"
run_probe coreimage_builtins "$@"
run_probe task_metrics_relay "$@"
run_probe selref_alias_dispatch "$@"
run_probe selref_dlopen "$@"
run_probe selref_dlopen_category "$@"
run_probe cg_live_image "$@"
run_probe cg_iosurface_image_reference "$@"
run_probe cg_iosurface_premultiplied_sanitize "$@"
run_probe accessibility_absent_framework "$@"
run_probe link_presentation_absent_framework "$@"
run_probe rsabssa "$@"
run_probe item_provider "$@"
run_probe samesite "$@"
run_probe suggested_filename "$@"
run_probe declared_types "$@"
run_probe date_components_formatter "$@"
run_probe protocol_class "$@"
run_probe backup_exclusion "$@"
run_probe shared_cookie_jar "$@"
run_probe cookie_change_churn "$@"
run_probe private_storage_session "$@"
run_probe session_invalidation "$@"
run_probe skip_preferred_client_certificate_lookup "$@"
run_probe secure_coding "$@"
run_probe url_request_coding "$@"
run_probe dictionary_subscript "$@"
run_probe url_request_attribution "$@"
run_probe session_credential_storage "$@"
run_probe dd_secure_coding "$@"
run_probe dd_mac_action "$@"
run_probe dd_result_categories "$@"
run_probe dd_highlight_scale "$@"
run_probe keyed_coding "$@"
run_probe strict_inline_values "$@"
run_probe url_response_coding "$@"
run_probe getentropy "$@"
run_probe mkostemp "$@"
run_probe atcalls "$@"
run_probe notify_tokens "$@"
run_probe user_dir_suffix "$@"
run_probe url_data_representation "$@"
run_probe relative_file_url "$@"
run_probe promised_item_values "$@"
run_probe language_minimization "$@"
run_probe volatile_domain "$@"
run_probe avf_display_color "$@"
run_probe avf_resource_loader_drain "$@"
run_probe avf_display_color_kvo "$@"
run_probe avf_display_layer_layout "$@"
run_probe avf_display_layer_transaction "$@"
run_probe constant_packet_input "$@"
run_probe delay_mode_excess_input "$@"
run_probe optical_size "$@"
run_probe face_selection "$@"
run_probe font_provenance "$@"
run_probe font_data_descriptors "$@"
run_probe woff_container_length "$@"
run_probe font_collections "$@"
run_probe h264_parameter_sets "$@"
run_probe encode_cadence "$@"
run_probe decode_colour_description "$@"
run_probe decode_error_contract "$@"
run_probe force_key_frame "$@"
run_probe encode_low_latency "$@"
run_probe pixel_buffer_conformer "$@"
run_probe public_suffix "$@"
run_probe cookie_notifications "$@"
run_probe cookie_foreign_changes "$@"
run_probe display_p3_profile "$@"
run_probe pq_profile "$@"
run_probe icc_matrix_shaper "$@"
run_probe named_color_spaces "$@"
run_probe hdr_gainmap "$@"
run_probe cmyk_row_mask "$@"
run_probe colr_filled_paths "$@"
run_probe color_glyph_fill_alpha "$@"
run_probe feature_clear "$@"
run_probe descriptor_options "$@"
run_probe descriptor_traits "$@"
run_probe sbix_bitmap_placement "$@"
run_probe typo_metrics "$@"
run_probe font_heights "$@"
run_probe variable_font_tables "$@"
run_probe feature_settings_order "$@"
run_probe opentype_only_features "$@"
run_probe variation_axes "$@"
run_probe variation_axes_from_data "$@"
run_probe installed_variable_fonts "$@"
run_probe path_glyph_range "$@"
run_probe sbix_sanitizer "$@"
run_probe aat_validators "$@"
run_probe aat_dispatch "$@"
run_probe audiounit_max_frames "$@"
run_probe character_clusters "$@"
run_probe cluster_fallback "$@"
run_probe logical_order "$@"
run_probe run_origins "$@"
run_probe backdrop_layer "$@"
run_probe calayer_hierarchy "$@"
run_probe singular_transform "$@"
run_probe frame_rate_range "$@"
run_probe commit_handler_transaction "$@"
run_probe commit_handler_pre_order "$@"
run_probe shape_glyphs_context "$@"
run_probe css_family_language "$@"
run_probe clipped_glyphs "$@"
run_probe cg_clip_reach "$@"
run_probe user_installed_matching "$@"
run_probe gpos_last_pair_set "$@"
run_probe control_character_glyphs "$@"

if [ "$SELECTED" -eq 0 ]; then
    echo "No behaviour tests matched: $*"
    exit 2
fi
echo "### behaviour summary: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
