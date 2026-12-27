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

    /*
     * Reading one permission answer (AttachCamera.answer) and what is remembered (AttachCamera.next). A false answer
     * alone cannot tell "Deny", Back on the dialog and "already blocked" apart; the rationale before and after the
     * request and whether the answer came back instantly can.
     */
    private fun answer(
        granted: Boolean = false,
        before: Boolean = false,
        after: Boolean = false,
        deniedBefore: Boolean = false,
        instant: Boolean = false,
    ) = AttachCamera.answer(granted, rationaleBefore = before, rationaleAfter = after, deniedBefore = deniedBefore, instant = instant)

    /** First dialog, "Deny": the system now wants a rationale and will ask again. Not blocked; the next tap asks. */
    @Test fun firstDenialCanStillAsk() {
        val a = answer(before = false, after = true)
        assertEquals(CameraAnswer.Denied, a)
        val r = AttachCamera.next(AttachCamera.Record(), a)
        assertEquals(AttachCamera.Record(denied = true, blocked = false), r)
        assertFalse(AttachCamera.blocked(r, showRationale = true))
    }

    /** Second dialog (rationale before), "Don't allow" on Android 11+ or "Don't ask again" on 6-10: blocked from now on. */
    @Test fun secondDenialBlocks() {
        val a = answer(before = true, after = false, deniedBefore = true)
        assertEquals(CameraAnswer.BlockedNow, a)
        val r = AttachCamera.next(AttachCamera.Record(denied = true), a)
        assertTrue(r.blocked)
        assertTrue(AttachCamera.blocked(r, showRationale = false))
    }

    /** The user just refused in the dialog, so this answer itself is not a "nothing happened" case. */
    @Test fun secondDenialEvenIfItCameBackFastIsBlockedNow() {
        assertEquals(CameraAnswer.BlockedNow, answer(before = true, after = false, instant = true))
    }

    /**
     * First dialog dismissed with Back / tap outside: false, no rationale before or after, but a dialog was shown.
     * Must not be remembered as blocked: the next tap gets the system dialog again, not the settings dialog.
     */
    @Test fun backOnTheFirstDialogIsNotBlocked() {
        val a = answer(before = false, after = false, deniedBefore = false, instant = false)
        assertEquals(CameraAnswer.Dismissed, a)
        val r = AttachCamera.next(AttachCamera.Record(), a)
        assertEquals(AttachCamera.Record(), r)
        assertFalse(AttachCamera.blocked(r, showRationale = false))
    }

    /** Back on the second dialog: Android 11+ does not count it, the rationale stays, so it is still only denied. */
    @Test fun backOnTheSecondDialogKeepsAsking() {
        val a = answer(before = true, after = true, deniedBefore = true)
        assertEquals(CameraAnswer.Denied, a)
        assertFalse(AttachCamera.blocked(AttachCamera.next(AttachCamera.Record(denied = true), a), showRationale = true))
    }

    /** A dismissed dialog teaches nothing: an earlier record stays as it was. */
    @Test fun dismissedKeepsTheEarlierRecord() {
        val earlier = AttachCamera.Record(denied = true, blocked = false)
        assertEquals(earlier, AttachCamera.next(earlier, CameraAnswer.Dismissed))
    }

    /**
     * Already "don't ask again" (also when our record was lost, e.g. blocked on an older build): the system answers
     * false at once without a dialog. Show the settings dialog for this tap, but do not save it: the instant answer is
     * only a timing guess (see the next test).
     */
    @Test fun alreadyBlockedAnswersInstantly() {
        val a = answer(before = false, after = false, deniedBefore = false, instant = true)
        assertEquals(CameraAnswer.WasBlocked, a)
        val r = AttachCamera.next(AttachCamera.Record(), a)
        assertEquals(AttachCamera.Record(), r)
    }

    /**
     * 12/27 round 4: Back pressed on the very first dialog faster than INSTANT_MS reads as WasBlocked. It must not be
     * saved as blocked, or every later tap would go straight to the settings dialog and never show the system dialog.
     */
    @Test fun fastBackOnTheFirstDialogStillAsksNextTime() {
        val first = answer(before = false, after = false, deniedBefore = false, instant = true)
        assertEquals(CameraAnswer.WasBlocked, first)
        val r = AttachCamera.next(AttachCamera.Record(), first)
        assertFalse(r.blocked)
        // Next tap: the system still wants no rationale (Back is not counted as a denial), and we ask again.
        assertFalse(AttachCamera.blocked(r, showRationale = false))
        // And again after a second fast Back: still not remembered.
        val r2 = AttachCamera.next(r, answer(instant = true))
        assertFalse(AttachCamera.blocked(r2, showRationale = false))
    }

    /** An instant answer keeps whatever was known before: a single denial stays a denial, a real block stays a block. */
    @Test fun wasBlockedKeepsTheEarlierRecord() {
        val denied = AttachCamera.Record(denied = true, blocked = false)
        assertEquals(denied, AttachCamera.next(denied, CameraAnswer.WasBlocked))
        val blocked = AttachCamera.Record(denied = true, blocked = true)
        assertEquals(blocked, AttachCamera.next(blocked, CameraAnswer.WasBlocked))
    }

    /** A real block (rationale before, none after) is still saved, so the next tap opens the settings dialog without asking. */
    @Test fun blockedNowIsStillSaved() {
        val a = answer(before = true, after = false, deniedBefore = true, instant = false)
        assertEquals(CameraAnswer.BlockedNow, a)
        val r = AttachCamera.next(AttachCamera.Record(denied = true), a)
        assertEquals(AttachCamera.Record(denied = true, blocked = true), r)
        assertTrue(AttachCamera.blocked(r, showRationale = false))
        // Also when no earlier denial was recorded (record lost).
        assertTrue(AttachCamera.next(AttachCamera.Record(), answer(before = true, after = false)).blocked)
    }

    /** Granted after a saved block clears it, and an instant answer afterwards does not bring the block back. */
    @Test fun grantedAfterBlockClearsAndStaysClear() {
        val cleared = AttachCamera.next(AttachCamera.Record(denied = true, blocked = true), CameraAnswer.Granted)
        assertEquals(AttachCamera.Record(), cleared)
        assertEquals(AttachCamera.Record(), AttachCamera.next(cleared, CameraAnswer.WasBlocked))
        assertFalse(AttachCamera.blocked(cleared, showRationale = false))
    }

    /** Denied before with a rationale, and now no rationale before or after: treated as blocked even if not instant. */
    @Test fun deniedBeforeAndNoRationaleIsBlocked() {
        assertEquals(CameraAnswer.BlockedNow, answer(before = false, after = false, deniedBefore = true, instant = false))
    }

    /** Granted (in the dialog, or on a later tap after turning it on in Settings): earlier denials are forgotten. */
    @Test fun grantedClearsTheRecord() {
        assertEquals(CameraAnswer.Granted, answer(granted = true, before = true, after = false, deniedBefore = true))
        assertEquals(CameraAnswer.Granted, answer(granted = true, instant = true))
        val cleared = AttachCamera.next(AttachCamera.Record(denied = true, blocked = true), CameraAnswer.Granted)
        assertEquals(AttachCamera.Record(), cleared)
        assertFalse(AttachCamera.blocked(cleared, showRationale = false))
    }

    /** Before asking: never blocked (first tap, denied once, or only dismissed) means ask with the system dialog. */
    @Test fun notBlockedAsksWithTheSystemDialog() {
        assertFalse(AttachCamera.blocked(AttachCamera.Record(), showRationale = false))
        assertFalse(AttachCamera.blocked(AttachCamera.Record(), showRationale = true))
        assertFalse(AttachCamera.blocked(AttachCamera.Record(denied = true), showRationale = false))
    }

    /** Blocked earlier but the system wants a rationale again (reset in Settings): it will show its dialog, so ask. */
    @Test fun blockedButRationaleAgainAsks() {
        assertFalse(AttachCamera.blocked(AttachCamera.Record(denied = true, blocked = true), showRationale = true))
    }

    @Test fun instantMeansWithinTheLimit() {
        assertTrue(AttachCamera.instant(askedAt = 1_000L, answeredAt = 1_000L))
        assertTrue(AttachCamera.instant(askedAt = 1_000L, answeredAt = 1_000L + AttachCamera.INSTANT_MS - 1))
        assertFalse(AttachCamera.instant(askedAt = 1_000L, answeredAt = 1_000L + AttachCamera.INSTANT_MS))
        assertFalse(AttachCamera.instant(askedAt = 1_000L, answeredAt = 5_000L))
    }

    /** No launch time (0, e.g. lost) or a clock that went backwards: never call it instant, so nothing is blocked by mistake. */
    @Test fun unknownLaunchTimeIsNotInstant() {
        assertFalse(AttachCamera.instant(askedAt = 0L, answeredAt = 100L))
        assertFalse(AttachCamera.instant(askedAt = 2_000L, answeredAt = 1_000L))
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
