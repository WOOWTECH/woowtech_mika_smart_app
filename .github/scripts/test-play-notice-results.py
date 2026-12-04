"""Offline receipt mutations; none are Android execution evidence."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('notice', Path(__file__).with_name('play-notice-results.py'))
notice = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notice)


def payload():
    states = []
    for index, name in enumerate(notice.STATES):
        states.append(dict(name=name, sameWebView=True, elapsedRealtime=100 + index,
            dom=dict(synthetic=True, timeOrigin=1000, eventCount=0, submitCount=0, buttonCount=0,
                     emptyFields=index == 0, nonceMatches=index != 0, draftMatches=index != 0,
                     otherFieldEmpty=True, activeField=True, documentFocused=True),
            native=dict(windowId=5, attached=True, shown=True, width=320, height=127,
                        imeKnown=True, imeVisible=True, windowFocused=True)))
    return dict(schema=2, scenario='viewport', fontScale=2.0, requiresScroll=True, fieldId='composer', fieldKind='textarea',
                orientation='portrait', status='passed', phase='complete',
                draftSeedMethod='synthetic_document_seed', webTextInjection=True,
                keyboardTypingVerified=False, manualConnections=0, browserActions=1,
                cancelActions=1, confirmActions=0, browserAccepted=True, cancelAccepted=True,
                noticeHelpObserved=True, browserActionObserved=True, dialogObserved=True,
                helpTailReached=True, sameWebView=True, sameDocument=True, draftPreserved=True,
                noExternalLaunch=True, activityLaunchAttempts=0,
                activityMonitorScope='instrumented_app_startActivity', dialogWindowId=6,
                cleanup=dict(monitorRemoved=True), states=states,
                scrollActions=[dict(action=4096, attempts=1, accepted=True, windowId=5,
                                    scrollEventObserved=True, scrollY=48, maxScrollY=48)])


def status(code, method=notice.METHOD):
    return (f'INSTRUMENTATION_STATUS: class={notice.CLASS}\n'
            f'INSTRUMENTATION_STATUS: test={method}\nINSTRUMENTATION_STATUS: numtests=1\n'
            f'INSTRUMENTATION_STATUS_CODE: {code}\n')


def diagnostic(p):
    return 'INSTRUMENTATION_STATUS: play_notice_result=' + json.dumps(p) + '\nINSTRUMENTATION_STATUS_CODE: 2\n'


def raw(p):
    return status(1) + diagnostic(p) + status(0) + 'INSTRUMENTATION_CODE: -1\n'


class NoticeReceiptTest(unittest.TestCase):
    def reject(self, p):
        self.assertFalse(notice.audit(raw(p))['valid'])

    def test_complete_receipt_accepts(self):
        self.assertEqual({'valid': True, 'errors': []}, notice.audit(raw(payload())))

    def test_every_required_observation_missing_rejected(self):
        p = payload()
        objects = [()] + [('states', i) for i in range(7)]
        objects += [('states', i, 'native') for i in range(7)]
        objects += [('scrollActions', 0), ('cleanup',)]
        for path in objects:
            obj = p
            for key in path: obj = obj[key]
            for key in obj:
                q = copy.deepcopy(p); target = q
                for part in path: target = target[part]
                # Native IME booleans are relevant only at three keyboard-visible states.
                if path[:1] == ('states',) and path[-1:] == ('native',) and key in ('imeKnown','imeVisible','windowFocused') and path[1] not in (2,3,4):
                    continue
                del target[key]
                with self.subTest(path=path, key=key): self.reject(q)

    def test_text_replacement_reload_and_zero_height_refused(self):
        for index in range(1, 7):
            for section, key, value in [('dom','draftMatches',False), ('dom','nonceMatches',False),
                                        ('dom','timeOrigin',2000), ('dom','eventCount',1),
                                        ('native','height',0), ('native','windowId',8)]:
                q = payload(); q['states'][index][section][key] = value
                with self.subTest(index=index,key=key): self.reject(q)

    def test_actions_cleanup_and_typing_overclaims_refused(self):
        for key, value in [('webTextInjection',False), ('keyboardTypingVerified',True),
                           ('manualConnections',1), ('browserActions',2), ('cancelAccepted',False),
                           ('confirmActions',1), ('activityLaunchAttempts',1), ('dialogWindowId',5),
                           ('errorType','AssertionError'), ('status','failed')]:
            q=payload();q[key]=value
            with self.subTest(key=key): self.reject(q)
        for scroll in ([], payload()['scrollActions'] * 13,
                       [dict(payload()['scrollActions'][0], accepted=False)],
                       [dict(payload()['scrollActions'][0], attempts=2)],
                       [dict(payload()['scrollActions'][0], scrollY=49)]):
            q=payload();q['scrollActions']=scroll;self.reject(q)

    def test_missing_duplicate_late_wrong_method_or_failed_junit_refused(self):
        p=payload();good=raw(p)
        for text in ('', status(1)+status(0)+'INSTRUMENTATION_CODE: -1\n',
                     good.replace(status(0),status(-2)),good.replace(notice.METHOD,'anotherMethod'),
                     good.replace(diagnostic(p),diagnostic(p)*2),good+diagnostic(p),
                     good.replace('"schema": 2','"schema": 2, "schema": 2')):
            self.assertFalse(notice.audit(text)['valid'])

    def test_fit_is_separate_method_and_cannot_claim_scroll(self):
        q=payload();q.update(scenario='viewport-fit',fontScale=1.0,requiresScroll=False,
                            fitWithoutScrolling=True,scrollActions=[])
        output=raw(q).replace(notice.METHOD, 'playLoginNoticeCancelPreservesDraft')
        self.assertTrue(notice.audit(output, 'viewport-fit')['valid'])
        self.assertFalse(notice.audit(output)['valid'])
        self.assertFalse(notice.audit(raw(payload()), 'viewport-fit')['valid'])
        for key,value in [('fontScale',2.0), ('fontScale',True), ('fitWithoutScrolling',False),
                          ('requiresScroll',True), ('scrollActions',payload()['scrollActions'])]:
            p=copy.deepcopy(q);p[key]=value
            out=raw(p).replace(notice.METHOD, 'playLoginNoticeCancelPreservesDraft')
            with self.subTest(key=key,value=value): self.assertFalse(notice.audit(out,'viewport-fit')['valid'])
        for scale in (1.0, True, '2.0', float('nan'), float('inf')):
            p=payload();p['fontScale']=scale;self.reject(p)

    def test_cleanup_boolean_and_scroll_order_are_strict(self):
        q=payload();q['cleanup']['monitorRemoved']=1;self.reject(q)
        for directions in ([8192], [8192,4096], [4096,8192,4096]):
            q=payload();q['scrollActions']=[dict(q['scrollActions'][0], action=d) for d in directions]
            with self.subTest(directions=directions): self.reject(q)
        q=payload();q['scrollActions'].append(dict(q['scrollActions'][0], action=8192,scrollY=0))
        self.assertTrue(notice.audit(raw(q))['valid'])


if __name__ == '__main__':
    unittest.main()
