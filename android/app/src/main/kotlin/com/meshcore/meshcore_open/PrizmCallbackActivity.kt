package com.meshcore.meshcore_open

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.os.Bundle

// Receives the Prizm sign-in App Link (https://mqtt.nodakmesh.org/app/callback)
// and hands it to the running MainActivity, closing the Custom Tab above it.
//
// MainActivity can't take the link itself: with taskAffinity="" and the
// browser launching the link in a new task, Android would start a second
// MainActivity (a second Flutter engine) instead of the one that is waiting
// for the code. Starting MainActivity inside its own task with CLEAR_TOP and
// SINGLE_TOP delivers the link to the existing instance (onNewIntent, where
// app_links reads it) and removes the Custom Tab.
class PrizmCallbackActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val forward = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = intent?.data
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val task = getSystemService(ActivityManager::class.java)?.appTasks?.firstOrNull {
            it.taskInfo.baseActivity?.className == MainActivity::class.java.name
        }
        if (task != null) {
            task.startActivity(this, forward, null)
        } else {
            startActivity(forward.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        finish()
    }
}
