package com.opengm.adb

/** What a computer, a phone or the helper itself runs on the Gym Monster over Wireless debugging. The Mac app has the same lines. */
object HelperShell {
    const val PACKAGE = "com.opengm.helper"

    /** Switches screen control on without Android's accessibility page, keeping any other service that is on.
     *  Android can undo it while it is still noticing a new app, so this looks again and repeats. */
    const val SCREEN_CONTROL = "s=$PACKAGE/$PACKAGE.SpeedianceAccessibilityService; " +
        "for i in 1 2 3 4; do c=\$(settings get secure enabled_accessibility_services); " +
        "case \"\$c\" in *$PACKAGE/*) ;; null|'') settings put secure enabled_accessibility_services \$s;; *) settings put secure enabled_accessibility_services \"\$c:\$s\";; esac; " +
        "settings put secure accessibility_enabled 1; sleep 2; case \"\$(settings get secure enabled_accessibility_services)\" in *$PACKAGE/*) exit 0;; esac; done; exit 1"

    /** Speediance's Android does not let the helper touch the screen, so a small part of it runs with the shell's rights. */
    const val START_TOUCH = "u=\$(pm list packages -U $PACKAGE | sed -n 's/^package:$PACKAGE uid://p'); " +
        "p=\$(pm path $PACKAGE | head -1 | cut -d: -f2); [ -n \"\$u\" ] && [ -n \"\$p\" ] && " +
        "(CLASSPATH=\$p setsid app_process / --nice-name=opengm-touch $PACKAGE.TouchServer \$u </dev/null >/dev/null 2>&1 &)"
}
