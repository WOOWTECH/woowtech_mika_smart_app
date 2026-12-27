package com.wangzan101.mika.ui

import com.wangzan101.mika.i18n.ChineseTexts
import com.wangzan101.mika.i18n.EnglishTexts
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/**
 * WOOWTECH fork: the chat camera tile must ask for CAMERA first when the build declares it (woowtech flavor),
 * otherwise ACTION_IMAGE_CAPTURE throws SecurityException and the app crashes.
 */
class AttachCameraTest {
    @Test fun declaredButNotGrantedAsksFirst() {
        assertEquals(CameraStep.AskPermission, AttachCamera.step(declared = true, granted = false))
    }

    @Test fun grantedLaunchesTheCamera() {
        assertEquals(CameraStep.Launch, AttachCamera.step(declared = true, granted = true))
    }

    /** Upstream does not declare CAMERA: the capture intent needs no permission there, so do not ask. */
    @Test fun undeclaredLaunchesWithoutAsking() {
        assertEquals(CameraStep.Launch, AttachCamera.step(declared = false, granted = false))
        assertEquals(CameraStep.Launch, AttachCamera.step(declared = false, granted = true))
    }

    /** The crash seen on .10, woow.36 and .38: SecurityException from starting the capture intent. */
    @Test fun securityExceptionIsAPermissionFailure() {
        val e = SecurityException("Permission Denial: starting Intent { act=android.media.action.IMAGE_CAPTURE } with revoked permission android.permission.CAMERA")
        assertEquals(CameraFailure.NoPermission, AttachCamera.failure(e))
    }

    /** Never denied (first tap, or the last answer was not recorded as a denial): ask with the system dialog. */
    @Test fun neverDeniedIsNotBlocked() {
        assertFalse(AttachCamera.blocked(denied = false, showRationale = false))
        assertFalse(AttachCamera.blocked(denied = false, showRationale = true))
    }

    /** Denied once, the system still wants a rationale: it will show its dialog again, so ask. */
    @Test fun deniedWithRationaleCanStillAsk() {
        assertFalse(AttachCamera.blocked(denied = true, showRationale = true))
    }

    /** "Don't ask again" (or denied twice on Android 11+): only the app's permission page can turn it back on. */
    @Test fun deniedWithoutRationaleIsBlocked() {
        assertTrue(AttachCamera.blocked(denied = true, showRationale = false))
    }

    @Test fun otherErrorsAreOther() {
        assertEquals(CameraFailure.Other, AttachCamera.failure(IllegalStateException("launcher not registered")))
        assertEquals(CameraFailure.Other, AttachCamera.failure(IllegalArgumentException("Failed to find configured root")))
    }
}

class AttachCameraCopyTest {
    @get:Rule val texts = ChineseTexts()

    @Test fun deniedAndFailedSayWhatHappensNext() {
        val denied = AttachCopy.CAMERA_DENIED
        val failed = AttachCopy.CAMERA_FAILED
        assertTrue(denied, denied.contains("相机") && denied.contains("相册") && denied.contains("设置"))
        assertTrue(failed, failed.contains("相机") && failed.contains("相册"))
        assertNotEquals(denied, failed)
        assertNotEquals(AttachCopy.NO_CAMERA, denied)
    }

    @Test fun blockedDialogOffersSettingsAndThePhotoPicker() {
        assertTrue(AttachCopy.CAMERA_BLOCKED_TITLE, AttachCopy.CAMERA_BLOCKED_TITLE.contains("相机"))
        assertTrue(AttachCopy.CAMERA_BLOCKED_BODY, AttachCopy.CAMERA_BLOCKED_BODY.contains("设置") && AttachCopy.CAMERA_BLOCKED_BODY.contains("相册"))
        assertEquals("去设置", AttachCopy.OPEN_SETTINGS)
        assertTrue(AttachCopy.CAMERA_USE_ALBUM, AttachCopy.CAMERA_USE_ALBUM.contains("相册"))
    }
}

class AttachCameraEnglishCopyTest {
    @get:Rule val texts = EnglishTexts()

    @Test fun englishCopyIsFilledIn() {
        assertTrue(AttachCopy.CAMERA_DENIED, AttachCopy.CAMERA_DENIED.contains("Settings"))
        assertTrue(AttachCopy.CAMERA_FAILED, AttachCopy.CAMERA_FAILED.contains("camera"))
        assertTrue(AttachCopy.CAMERA_BLOCKED_BODY, AttachCopy.CAMERA_BLOCKED_BODY.contains("Settings"))
        assertEquals("Open Settings", AttachCopy.OPEN_SETTINGS)
    }
}
