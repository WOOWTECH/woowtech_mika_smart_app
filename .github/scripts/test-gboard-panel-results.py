"""Offline synthetic receipts; no device, keyboard action or runtime pass claim."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('panels', Path(__file__).with_name('gboard-panel-results.py'))
panels = importlib.util.module_from_spec(spec)
spec.loader.exec_module(panels)


def node(index, parent, depth, label=None, actions=(), children=0):
    return dict(index=index, parent=parent, depth=depth, text=label, description=None,
                resource=None, **{'class': 'android.view.View'}, visible=True, enabled=True,
                checked=False, selected=False, checkable=False, editable=False, scrollable=False,
                accessibilityFocused=False,
                childCount=children, actions=list(actions))


def screen(name, opt_in=False, cleanup_reopen=True, opt_in_reopen=True):
    if name in panels.ACTIONS:
        labels, action_id = panels.ACTIONS[name]
        # Valid label-child -> actionable ancestor: do not insist that parent text matches.
        nodes = [node(0, -1, 0, children=1), node(1, 0, 1, actions=(action_id,), children=1),
                 node(2, 1, 2, labels[0])]
        action = dict(labels=list(labels), labelIndices=[2], actionIndex=1,
                      actionId=action_id, attempts=1, accepted=True)
        if name == 'clipboard_enable':
            nodes[1]['accessibilityFocused'] = nodes[2]['accessibilityFocused'] = True
        if name == 'clipboard_reopen_after_enable':
            # Actual outside-panel toolbar: description, not the text header.
            nodes[2]['text'], nodes[2]['description'] = None, 'Clipboard'
        if name in ('paste_clipboard_tile', 'select_owned_clip', 'delete_owned_clip'):
            nodes[0]['childCount'] += 2
            nodes += [node(3, 0, 1, 'Clipboard'), node(4, 0, 1, 'Turn off clipboard')]
        if name not in ('open_emoji_panel', 'insert_emoji'):
            guards = [3, 4] if name in ('paste_clipboard_tile', 'select_owned_clip', 'delete_owned_clip') else []
            action['freshness'] = dict(refreshedIndices=[2, 1] + guards, matched=True)
    else:
        labels = ['Clipboard']
        if name == 'emoji_panel_ready':
            labels = ['grinning face']
        elif name == 'clipboard_admission' and opt_in:
            labels = ['Turn on clipboard.', 'Clipboard']
        elif name == 'clipboard_post_enable_location' and opt_in_reopen:
            labels = [None]
        elif name == 'clipboard_cleanup_location' and cleanup_reopen:
            labels = ['Open features menu']
        elif name in ('clipboard_reopened', 'clipboard_cleanup_location'):
            labels += [panels.TEXT['clipboard'], 'Turn off clipboard']
        else:
            labels.append('Turn off clipboard')
        nodes = [node(0, -1, 0, children=len(labels))]
        nodes += [node(i, 0, 1, label) for i, label in enumerate(labels, 1)]
        if name == 'clipboard_post_enable_location' and opt_in_reopen:
            nodes[1].update(description='Clipboard', actions=[16])
        action = None
    result = dict(complete=True, windowId=71, nodes=nodes, nodeCount=len(nodes), treeBytes=1024,
                  polls=1, incompletePolls=0, navigationObservations=[], queryElapsedMs=15)
    if action is not None:
        result['action'] = action
    return result


def fixtures(field='editor', panel='emoji', opt_in=False, composed=False, cleanup_reopen=True, opt_in_reopen=True):
    identity = dict(zip(('fieldId', 'fieldKind'), panels.FIELDS[field]))
    names = (['open_emoji_panel', 'emoji_panel_ready', 'insert_emoji'] if panel == 'emoji' else
             ['open_clipboard_panel', 'clipboard_admission'] +
             (['clipboard_focus_enable', 'clipboard_enable', 'clipboard_post_enable_location'] +
              (['clipboard_reopen_after_enable'] if opt_in_reopen else []) if opt_in else []) +
             ['clipboard_enabled', 'paste_clipboard_tile', 'clipboard_cleanup_location'] +
             (['reopen_features_menu', 'reopen_clipboard_panel'] if cleanup_reopen else []) +
             ['clipboard_reopened', 'select_owned_clip', 'delete_owned_clip', 'owned_clip_absent'])
    if panel == 'clipboard-draft':
        names = names[:names.index('clipboard_cleanup_location')]
    stages = [dict(stage=name, sequence=i, status='observed', screen=screen(name, opt_in, cleanup_reopen, opt_in_reopen))
              for i, name in enumerate(names)]
    states = []
    for i, name in enumerate(panels.STATES):
        text = '' if i < 2 else panels.TEXT[panel]
        length = len(text.encode('utf-16-le')) // 2
        events = int(i >= 2)
        composition = int(composed) * events
        dom = dict(identity, value=text, valueLength=length, selectionStart=length, selectionEnd=length,
                   activeField=True, documentFocused=True, otherFieldEmpty=True, valueTruncated=False,
                   otherFieldEvents=0, starts=composition, updates=composition * 2, ends=composition,
                   inputs=events, focusout=0, documentFocusout=0, submitCount=0, buttonCount=0,
                   lastInputIsComposing=False if events else None,
                   lastCompositionBoundary='compositionend' if composition else None, elapsedRealtimeMs=1000 + i)
        if field == 'editor':
            dom.update(activeEditor=True, textareaEmpty=True)
        states.append(dict(name=name, dom=dom))
    receipt = dict(identity, schema=1, panel=panel, status='passed', phase='complete', manualConnections=0,
                   webTextInjection=False, axPasteUsed=False, disposableAvdRequired=True,
                   privatePreferencesRestored=False, clipboardWritten=panel != 'emoji',
                   sameDocument=True, singlePanelDeliveryVerified=True, draftReopenVerified=True,
                   reopenActions=1, panelStageCount=len(stages), automationRestore={'verified': True}, states=states)
    if panel in ('clipboard', 'clipboard-draft'):
        receipt.update(clipboardInitiallyEmpty=True, clipboardCleared=True, clipboardEmptyAfter=True,
                       ownedHistoryTileRemoved=True, clipboardOptInRequired=opt_in,
                       cleanupReopenRequired=cleanup_reopen)
        if opt_in:
            receipt['optInReopenRequired'] = opt_in_reopen
        if panel == 'clipboard-draft':
            del receipt['ownedHistoryTileRemoved'], receipt['cleanupReopenRequired']
            receipt['historyCleanupRequested'] = False
    return receipt, stages


def status(field, panel, code):
    return (f'INSTRUMENTATION_STATUS: class={panels._framing.CLASS}\n'
            f'INSTRUMENTATION_STATUS: test={panels.METHODS[field, panel]}\n'
            f'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {code}\n')


def record(key, data):
    return f'INSTRUMENTATION_STATUS: {key}={json.dumps(data)}\nINSTRUMENTATION_STATUS_CODE: 2\n'


def raw(receipt, stages, field='editor', panel='emoji'):
    return (status(field, panel, 1) + ''.join(record(panels.STAGE_KEY, s) for s in stages) +
            record(panels._framing.KEY, receipt) + status(field, panel, 0) + 'INSTRUMENTATION_CODE: -1\n')


def timed_refusal():
    r, stages = fixtures(field='textarea', panel='clipboard-draft')
    r.update(pasteObservationSchema=1, status='failed', phase='paste_clipboard_tile',
             failurePhase='paste_clipboard_tile', failureType='IllegalStateException')
    r['states'] = r['states'][:2]
    for key in ('sameDocument', 'singlePanelDeliveryVerified', 'draftReopenVerified', 'reopenActions'):
        r.pop(key)
    stage = stages[-1]
    stage.update(status='failed', failureType='IllegalStateException')
    stage['screen']['action'].update(accepted=False, timing=dict(schema=1,
        startedElapsedRealtimeMs=100, endedElapsedRealtimeMs=163,
        startedUptimeMs=90, endedUptimeMs=153, elapsedMs=63, uptimeMs=63,
        timeoutCauseEstablished=False))
    dom = copy.deepcopy(r['states'][1]['dom'])
    dom.update(status='observed', sameDocument=True, capturedElapsedRealtimeMs=170)
    tree = copy.deepcopy(stage['screen']); tree.pop('action')
    tree.update(windowType=2, packageMatchesGboard=True, sameWindow=True)
    d = dict(schema=1, stage='paste_clipboard_tile', sequence=stage['sequence'],
             fieldId='composer', fieldKind='textarea', panel='clipboard-draft',
             expectedWindowId=71, actionIndex=1, actionId=16, accepted=False,
             originalFailureRetained=True, additionalActions=0,
             readMode='accessibility_snapshot_no_cache_clear', delay='none', atomic=False,
             mayUseCachedNodes=True, waitBudgetMs=2000, startedElapsedRealtimeMs=164,
             elapsedMs=30, inFlight=False, status='collected', dom=dom,
             panelObservation=dict(status='observed', snapshot=tree, capturedElapsedRealtimeMs=175))
    return r, stages, d


def refusal_raw(r, stages, d):
    return (status('textarea', 'clipboard-draft', 1) +
            ''.join(record(panels.STAGE_KEY, s) for s in stages[:-1]) +
            (record(panels.PASTE_KEY, d) if d is not None else '') +
            record(panels.STAGE_KEY, stages[-1]) + record(panels._framing.KEY, r) +
            status('textarea', 'clipboard-draft', -2) + 'INSTRUMENTATION_CODE: -1\n')


class PasteObservationTests(unittest.TestCase):
    def inspect(self, r, stages, d, output=None):
        errors = []
        result = panels._paste_observation(output or refusal_raw(r, stages, d),
            panels._framing.CLASS + '#' + panels.METHODS['textarea', 'clipboard-draft'], r, stages, errors)
        return result, errors

    def test_refusal_observed_but_never_functional_pass(self):
        r, s, d = timed_refusal()
        observation, errors = self.inspect(r, s, d)
        self.assertEqual([], errors)
        self.assertEqual('observed', observation['status'])
        result = panels.audit(refusal_raw(r, s, d), 'textarea', 'clipboard-draft')
        self.assertFalse(result['valid'])
        self.assertIn('Selected JUnit method did not pass', result['errors'])

    def test_delivered_dom_after_refusal_still_not_pass(self):
        r, s, d = timed_refusal()
        d['dom'].update(value=panels.TEXT['clipboard'], valueLength=6, inputs=1,
                        selectionStart=6, selectionEnd=6)
        self.assertEqual([], self.inspect(r, s, d)[1])
        self.assertFalse(panels.audit(refusal_raw(r, s, d), 'textarea', 'clipboard-draft')['valid'])

    def test_missing_duplicate_late_wrong_code_and_wrong_method(self):
        r, s, d = timed_refusal(); valid = refusal_raw(r, s, d)
        for bad in (refusal_raw(r, s, None), valid.replace(record(panels.PASTE_KEY, d), record(panels.PASTE_KEY, d) * 2),
                    valid.replace(record(panels.PASTE_KEY, d), '') + record(panels.PASTE_KEY, d),
                    valid.replace(record(panels.PASTE_KEY, d), record(panels.PASTE_KEY, d).replace('CODE: 2', 'CODE: 0')),
                    valid.replace('actualGboardTextareaClipboardDraft', 'actualGboardEditorClipboardDraft')):
            with self.subTest(bad=bad[:40]):
                self.assertTrue(self.inspect(r, s, d, bad)[1])
                self.assertFalse(panels.audit(bad, 'textarea', 'clipboard-draft')['valid'])

    def test_malformed_oversized_duplicate_json(self):
        r, s, d = timed_refusal(); original = record(panels.PASTE_KEY, d)
        for value in ('{', '{"schema":1,"schema":1}', '"' + 'a' * (160 * 1024) + '"'):
            bad = refusal_raw(r, s, d).replace(original, f'INSTRUMENTATION_STATUS: {panels.PASTE_KEY}={value}\nINSTRUMENTATION_STATUS_CODE: 2\n')
            self.assertTrue(self.inspect(r, s, d, bad)[1])

    def test_timing_missing_type_order_arithmetic(self):
        for key, value in (('elapsedMs', True), ('elapsedMs', -1), ('endedElapsedRealtimeMs', 99),
                           ('uptimeMs', 64), ('startedUptimeMs', None), ('timeoutCauseEstablished', True)):
            r, s, d = timed_refusal(); s[-1]['screen']['action']['timing'][key] = value
            self.assertTrue(self.inspect(r, s, d)[1], key)
        r, s, d = timed_refusal(); del s[-1]['screen']['action']['timing']
        self.assertTrue(self.inspect(r, s, d)[1])

    def test_scope_types_window_and_no_action_guards(self):
        for key, value in (('schema', True), ('fieldId', 'editor'), ('expectedWindowId', 72),
                           ('actionIndex', 2), ('accepted', True), ('additionalActions', 1),
                           ('originalFailureRetained', False), ('atomic', True), ('inFlight', 0),
                           ('startedElapsedRealtimeMs', 162), ('waitBudgetMs', 3000)):
            r, s, d = timed_refusal(); d[key] = value
            self.assertTrue(self.inspect(r, s, d)[1], key)

    def test_incomplete_or_cross_window_panel_and_late_dom(self):
        for key, value in (('complete', False), ('nodeCount', 99), ('windowId', 72), ('windowType', 1),
                           ('packageMatchesGboard', False), ('sameWindow', False)):
            r, s, d = timed_refusal(); d['panelObservation']['snapshot'][key] = value
            self.assertTrue(self.inspect(r, s, d)[1], key)
        for key, value in (('capturedElapsedRealtimeMs', 3000), ('sameDocument', False), ('inputs', True),
                           ('activeField', 1), ('value', 'a' * 33)):
            r, s, d = timed_refusal(); d['dom'][key] = value
            self.assertTrue(self.inspect(r, s, d)[1], key)

    def test_timeout_unknown_and_cap_remain_explicit(self):
        r, s, d = timed_refusal()
        d.update(status='timeout', inFlight=True, dom={'status':'unavailable'}, panelObservation={'status':'unavailable'})
        result, errors = self.inspect(r, s, d)
        self.assertEqual([], errors); self.assertEqual('partial_or_unavailable', result['status'])
        d.update(status='capped', truncated=True); del d['dom'], d['panelObservation']
        self.assertEqual([], self.inspect(r, s, d)[1])
        d['truncated'] = False; self.assertTrue(self.inspect(r, s, d)[1])

    def test_observation_cannot_accompany_accepted_action_or_legacy_receipt(self):
        r, s, d = timed_refusal(); s[-1]['screen']['action']['accepted'] = True
        self.assertTrue(self.inspect(r, s, d)[1])
        r, s, d = timed_refusal(); del r['pasteObservationSchema']
        self.assertTrue(self.inspect(r, s, d)[1])

    def test_success_path_requires_timing_without_post_refusal_query(self):
        r, s = fixtures('textarea', 'clipboard-draft'); r['pasteObservationSchema'] = 1
        _, timed, _ = timed_refusal()
        s[-1]['screen']['action']['timing'] = timed[-1]['screen']['action']['timing']
        self.assertTrue(panels.audit(raw(r, s, 'textarea', 'clipboard-draft'), 'textarea', 'clipboard-draft')['valid'])
        del s[-1]['screen']['action']['timing']
        self.assertFalse(panels.audit(raw(r, s, 'textarea', 'clipboard-draft'), 'textarea', 'clipboard-draft')['valid'])

    def test_new_cohort_is_single_textarea_draft_and_old_matrix_unchanged(self):
        workflow = Path(__file__).parents[1] / 'workflows/webview-empty-subtree-emulator.yml'
        text = workflow.read_text()
        self.assertIn('clipboard-draft, textarea-clipboard-draft, textarea-clipboard-onboarding, draft-and-textarea-diagnostic', text)
        fields = next(line for line in text.splitlines() if line.strip().startswith('field: ${{'))
        scenarios = next(line for line in text.splitlines() if line.strip().startswith('scenario: ${{'))
        self.assertIn("inputs.cohort == 'textarea-clipboard-draft' ||", fields)
        self.assertIn("&& '[\"textarea\"]'", fields)
        self.assertIn("inputs.cohort == 'textarea-clipboard-draft' && '[\"clipboard-draft\"]'", scenarios)
        self.assertIn('c61401664d9b3041e43879a2c1c0fa28050b5431', text)


def onboarding_fixtures(reopen=True):
    r, stages = fixtures(field='textarea', panel='clipboard-draft', opt_in=True, opt_in_reopen=reopen)
    r.update(clipboardEnableControl='onboarding-button', pasteObservationSchema=1)
    _, timed, _ = timed_refusal()
    stages[-1]['screen']['action']['timing'] = copy.deepcopy(timed[-1]['screen']['action']['timing'])
    for stage in stages:
        if stage['stage'] not in ('clipboard_focus_enable', 'clipboard_enable'):
            continue
        enable = stage['stage'] == 'clipboard_enable'
        stage['stage'] = 'clipboard_enable_onboarding' if enable else 'clipboard_focus_onboarding'
        action_id = 16 if enable else 64
        nodes = [node(0, -1, 0, children=3), node(1, 0, 1, 'Turn on Clipboard', actions=(action_id,)),
                 node(2, 0, 1, 'Clipboard'), node(3, 0, 1, 'Turn on clipboard.')]
        nodes[1].update(description='Turn on Clipboard', accessibilityFocused=enable,
                        **{'class': 'android.widget.Button'})
        stage['screen'].update(nodes=nodes, nodeCount=4, action=dict(labels=['Turn on Clipboard'],
            labelIndices=[1], actionIndex=1, actionId=action_id, attempts=1, accepted=True,
            freshness={'refreshedIndices':[1,2,3], 'matched':True}))
    return r, stages


def onboarding_raw(r, stages):
    return raw(r, stages, 'textarea', 'clipboard-draft').replace(
        panels.METHODS['textarea', 'clipboard-draft'], panels.ONBOARDING_METHOD)


class OnboardingAuditTests(unittest.TestCase):
    def audit(self, r, stages):
        return panels.audit(onboarding_raw(r, stages), 'textarea', 'clipboard-onboarding')

    def rejects(self, r, stages):
        result = self.audit(r, stages)
        self.assertFalse(result['valid'], result)

    def test_independent_body_positive_both_observed_transition_branches(self):
        for reopen in (False, True):
            r, stages = onboarding_fixtures(reopen)
            self.assertTrue(self.audit(r, stages)['valid'], self.audit(r, stages))

    def test_exact_method_field_and_old_toolbar_not_interchangeable(self):
        r, stages = onboarding_fixtures()
        self.assertFalse(panels.audit(onboarding_raw(r, stages), 'editor', 'clipboard-onboarding')['valid'])
        self.assertFalse(panels.audit(onboarding_raw(r, stages), 'textarea', 'clipboard-draft')['valid'])
        self.assertFalse(panels.audit(raw(r, stages, 'textarea', 'clipboard-draft'), 'textarea', 'clipboard-onboarding')['valid'])
        r, stages = fixtures('textarea', 'clipboard-draft', opt_in=True)
        self.assertFalse(self.audit(r, stages)['valid'])

    def test_fresh_optin_and_control_marker_required(self):
        for key, value in (('clipboardEnableControl', None), ('clipboardEnableControl', 'toolbar'),
                           ('clipboardOptInRequired', False), ('clipboardOptInRequired', 1)):
            r, stages = onboarding_fixtures(); r[key] = value; self.rejects(r, stages)

    def test_no_old_toolbar_stage_and_no_fallback_or_duplicate_action(self):
        for i in (2, 3):
            for kind in ('old', 'duplicate', 'missing', 'rejected', 'twice', 'wrong_action'):
                r, stages = onboarding_fixtures()
                if kind == 'old': stages[i]['stage'] = ('clipboard_focus_enable', 'clipboard_enable')[i-2]
                elif kind == 'duplicate': stages.insert(i, copy.deepcopy(stages[i])); r['panelStageCount'] += 1
                elif kind == 'missing': stages.pop(i); r['panelStageCount'] -= 1
                elif kind == 'rejected': stages[i]['screen']['action']['accepted'] = False
                elif kind == 'twice': stages[i]['screen']['action']['attempts'] = 2
                else: stages[i]['screen']['action']['actionId'] = 32
                with self.subTest(stage=i,kind=kind): self.rejects(r, stages)

    def test_exact_body_identity_not_toolbar_or_ancestor(self):
        for key, value in (('class', 'android.widget.FrameLayout'), ('text', 'Turn on clipboard.'),
                           ('description', 'Turn on clipboard.'), ('visible', False), ('enabled', False)):
            r, stages = onboarding_fixtures(); stages[3]['screen']['nodes'][1][key] = value
            self.rejects(r, stages)
        r, stages = onboarding_fixtures()
        screen_data = stages[3]['screen']; screen_data['nodes'][1]['actions'] = []
        screen_data['nodes'][0]['actions'] = [16]
        screen_data['action'].update(actionIndex=0, freshness={'refreshedIndices':[1,0,2,3],'matched':True})
        self.rejects(r, stages)

    def test_unique_body_focus_refresh_and_header_required(self):
        r, stages = onboarding_fixtures(); stages[3]['screen']['nodes'][1]['accessibilityFocused']=False
        self.rejects(r, stages)
        for mutation in ('focus_type','refresh','header','duplicate_body'):
            r, stages = onboarding_fixtures(); screen_data=stages[3]['screen']
            if mutation=='focus_type': screen_data['nodes'][1]['accessibilityFocused']=1
            elif mutation=='refresh': screen_data['action']['freshness']['matched']=False
            elif mutation=='header': screen_data['nodes'][2]['text']='Other'
            else:
                copy_node=copy.deepcopy(screen_data['nodes'][1]); copy_node['index']=4
                screen_data['nodes'].append(copy_node); screen_data['nodes'][0]['childCount']+=1
                screen_data['nodeCount']+=1
            self.rejects(r, stages)

    def test_body_success_does_not_replace_panel_or_paste_and_draft_assertions(self):
        for mutation in ('enabled','paste_refused','no_reopen','history_claim','cleanup'):
            r, stages = onboarding_fixtures()
            if mutation=='enabled': next(s for s in stages if s['stage']=='clipboard_enabled')['screen']['nodes'][2]['text']='Other'
            elif mutation=='paste_refused': stages[-1]['screen']['action']['accepted']=False
            elif mutation=='no_reopen': r['states'].pop()
            elif mutation=='history_claim': r['ownedHistoryTileRemoved']=True
            else: r['clipboardCleared']=False
            self.rejects(r, stages)

    def test_onboarding_paste_refusal_keeps_5fd_observation_and_failure(self):
        r, stages, d = timed_refusal()
        r['clipboardEnableControl']='onboarding-button'
        output=refusal_raw(r, stages, d).replace(panels.METHODS['textarea','clipboard-draft'],panels.ONBOARDING_METHOD)
        errors=[]
        result=panels._paste_observation(output, panels._framing.CLASS+'#'+panels.ONBOARDING_METHOD, r, stages, errors)
        self.assertEqual(errors,[]); self.assertEqual(result['status'],'observed')
        self.assertFalse(panels.audit(output,'textarea','clipboard-onboarding')['valid'])


class PanelAuditTests(unittest.TestCase):
    def test_history_flag_cannot_disable_history_in_original_method(self):
        r, s = fixtures(panel='clipboard')
        r['historyCleanupRequested'] = False
        self.rejects(r, s, panel='clipboard')

    def test_draft_and_history_methods_cannot_substitute_for_each_other(self):
        for field in panels.FIELDS:
            for source, target in (('clipboard', 'clipboard-draft'), ('clipboard-draft', 'clipboard')):
                r, s = fixtures(field=field, panel=source)
                self.assertFalse(panels.audit(raw(r, s, field, source), field, target)['valid'])

    def test_draft_must_explicitly_exclude_history_cleanup(self):
        r, s = fixtures(panel='clipboard-draft')
        for value in (None, True, 0, 'false'):
            r['historyCleanupRequested'] = value
            self.rejects(r, s, panel='clipboard-draft')
        del r['historyCleanupRequested']
        self.rejects(r, s, panel='clipboard-draft')

    def test_draft_rejects_history_success_or_diagnostic_claims(self):
        for key in ('ownedHistoryTileRemoved', 'cleanupReopenRequired', 'cleanupDiagnosticOnly',
                    'cleanupCompleted', 'cleanupDomStates', 'cleanupSelectionActions',
                    'cleanupDeleteActions', 'clipboardEditInventory'):
            for value in (False, True, 0, []):
                r, s = fixtures(panel='clipboard-draft'); r[key] = value
                self.rejects(r, s, panel='clipboard-draft')

    def test_draft_delivery_alone_cannot_replace_hide_reopen(self):
        r, s = fixtures(panel='clipboard-draft')
        r['states'] = r['states'][:3]
        r['draftReopenVerified'] = True
        self.rejects(r, s, panel='clipboard-draft')

    def test_draft_keeps_real_panel_and_fresh_single_action_requirements(self):
        for change in ('refused', 'unrefreshed', 'multiple', 'suggestion'):
            r, s = fixtures(panel='clipboard-draft')
            sc = next(x['screen'] for x in s if x['stage'] == 'paste_clipboard_tile')
            if change == 'refused': sc['action']['accepted'] = False
            if change == 'unrefreshed': del sc['action']['freshness']
            if change == 'multiple': sc['action']['attempts'] = 2
            if change == 'suggestion': sc['nodes'][3]['text'] = None
            self.rejects(r, s, panel='clipboard-draft')

    def test_clipboard_edit_inventory_never_establishes_history_removal(self):
        for field in panels.FIELDS:
            r, s = fixtures(field=field, panel='clipboard')
            r.update(cleanupDiagnosticOnly=True, cleanupCompleted=False,
                     cleanupSelectionActions=0, cleanupDeleteActions=0,
                     clipboardEditInventory={'editModeVerified': False, 'selectionVerified': False})
            start = next(i for i, stage in enumerate(s) if stage['stage'] == 'select_owned_clip')
            s = s[:start] + [dict(stage='open_clipboard_edit_menu', sequence=start,
                                 status='observed', screen=screen('reopen_features_menu')),
                            dict(stage='clipboard_edit_inventory', sequence=start+1,
                                 status='observed', screen=screen('clipboard_reopened'))]
            r['panelStageCount'] = len(s)
            # Even forged terminal success/history booleans cannot replace the absent
            # selection, deletion and bounded post-deletion absence evidence.
            self.rejects(r, s, field=field, panel='clipboard')

    def rejects(self, receipt, stages, field='editor', panel='emoji'):
        result = panels.audit(raw(receipt, stages, field, panel), field, panel)
        self.assertFalse(result['valid'], result)
        self.assertTrue(result['errors'])

    def test_six_exact_methods_and_both_clipboard_admissions(self):
        for field in panels.FIELDS:
            for panel in panels.TEXT:
                for opt_in in ((False, True) if panel != 'emoji' else (False,)):
                    for composed in (False, True):
                        for cleanup_reopen in ((False, True) if panel == 'clipboard' else (False,)):
                            with self.subTest(field=field, panel=panel, opt_in=opt_in, composed=composed, cleanup_reopen=cleanup_reopen):
                                r, s = fixtures(field, panel, opt_in, composed, cleanup_reopen)
                                self.assertEqual(panels.audit(raw(r, s, field, panel), field, panel), {'valid': True, 'errors': []})

    def test_missing_or_wrong_typed_required_fields(self):
        for panel in panels.TEXT:
            original, stages = fixtures(panel=panel)
            for key, value in original.items():
                for bad in ('missing', None, [], 'wrong', True if type(value) is int else 1):
                    r = copy.deepcopy(original)
                    if bad == 'missing':
                        del r[key]
                    else:
                        r[key] = bad
                    with self.subTest(panel=panel, key=key, bad=bad):
                        self.rejects(r, stages, panel=panel)

    def test_stale_toolbar_cannot_be_clipboard_header(self):
        r, s = fixtures(panel='clipboard')
        for name in ('clipboard_admission', 'clipboard_enabled', 'clipboard_reopened', 'owned_clip_absent'):
            changed = copy.deepcopy(s)
            stage = next(x for x in changed if x['stage'] == name)
            node = stage['screen']['nodes'][1]
            node['description'], node['text'] = node['text'], None
            self.rejects(r, changed, panel='clipboard')

    def test_every_clipboard_action_requires_complete_well_typed_matching_freshness(self):
        names = set(panels.ACTIONS) - {'open_emoji_panel', 'insert_emoji'}
        for name in sorted(names):
            for mutation in ('missing', 'null', 'array', 'empty', 'unmatched', 'matched_integer',
                             'matched_string', 'missing_indices', 'empty_indices', 'indices_string',
                             'missing_source', 'missing_target', 'duplicate', 'extra', 'out_of_range',
                             'boolean_index', 'float_index', 'wrong_order', 'error_marker', 'stale_no_action'):
                r, s = fixtures(panel='clipboard', opt_in=True)
                sc = next(x['screen'] for x in s if x['stage'] == name)
                action = sc['action']; fresh = action['freshness']; indices = fresh['refreshedIndices']
                if mutation == 'missing':
                    del action['freshness']
                elif mutation in ('null', 'array', 'empty'):
                    action['freshness'] = {'null': None, 'array': [], 'empty': {}}[mutation]
                elif mutation in ('unmatched', 'matched_integer', 'matched_string'):
                    fresh['matched'] = {'unmatched': False, 'matched_integer': 1, 'matched_string': 'true'}[mutation]
                elif mutation == 'missing_indices':
                    del fresh['refreshedIndices']
                elif mutation == 'empty_indices':
                    fresh['refreshedIndices'] = []
                elif mutation == 'indices_string':
                    fresh['refreshedIndices'] = str(indices)
                elif mutation == 'missing_source':
                    fresh['refreshedIndices'] = indices[1:]
                elif mutation == 'missing_target':
                    fresh['refreshedIndices'] = [i for i in indices if i != action['actionIndex']]
                elif mutation == 'duplicate':
                    fresh['refreshedIndices'] = indices + [indices[0]]
                elif mutation == 'extra':
                    fresh['refreshedIndices'] = indices + [0]
                elif mutation == 'out_of_range':
                    fresh['refreshedIndices'] = indices + [len(sc['nodes'])]
                elif mutation == 'boolean_index':
                    fresh['refreshedIndices'] = [indices[0], True] + indices[2:]
                elif mutation == 'float_index':
                    fresh['refreshedIndices'] = [float(indices[0])] + indices[1:]
                elif mutation == 'wrong_order':
                    fresh['refreshedIndices'] = list(reversed(indices))
                elif mutation == 'error_marker':
                    fresh['refreshErrorType'] = 'IllegalStateException'
                else:
                    fresh['matched'] = False
                    action['attempts'] = 0
                    action.pop('accepted')
                with self.subTest(stage=name, mutation=mutation):
                    self.rejects(r, s, panel='clipboard')

    def test_freshness_must_include_both_visible_panel_guards_in_node_order(self):
        for name in ('paste_clipboard_tile', 'select_owned_clip', 'delete_owned_clip'):
            for indices in ([2, 1], [2, 1, 3], [2, 1, 4], [2, 1, 4, 3], [3, 4, 2, 1]):
                r, s = fixtures(panel='clipboard')
                sc = next(x['screen'] for x in s if x['stage'] == name)
                sc['action']['freshness']['refreshedIndices'] = indices
                self.assertTrue(panels._action(sc, *panels.ACTIONS[name]))
                with self.subTest(stage=name, indices=indices):
                    self.rejects(r, s, panel='clipboard')

    def test_freshness_deduplicates_target_and_covers_all_shared_label_sources(self):
        for direct_target in (False, True):
            r, s = fixtures(panel='clipboard')
            sc = next(x['screen'] for x in s if x['stage'] == 'paste_clipboard_tile')
            action = sc['action']
            if direct_target:
                sc['nodes'][2]['actions'] = [16]
                action['actionIndex'] = 2
                action['freshness']['refreshedIndices'] = [2, 3, 4]
            else:
                sc['nodes'].append(node(5, 1, 2, panels.TEXT['clipboard']))
                sc['nodes'][1]['childCount'] += 1
                sc['nodeCount'] += 1
                action['labelIndices'] = [2, 5]
                action['freshness']['refreshedIndices'] = [2, 5, 1, 3, 4]
            self.assertTrue(panels.audit(raw(r, s, panel='clipboard'), 'editor', 'clipboard')['valid'])
            action['freshness']['refreshedIndices'] += [action['actionIndex']]
            self.rejects(r, s, panel='clipboard')

    def test_freshness_refreshes_visible_on_guard_but_not_invisible_guard(self):
        for visible in (False, True):
            r, s = fixtures(panel='clipboard')
            sc = s[0]['screen']
            extra = node(3, 0, 1)
            extra.update(description='Turn on clipboard.', visible=visible)
            sc['nodes'].append(extra)
            sc['nodes'][0]['childCount'] += 1
            sc['nodeCount'] += 1
            expected = [2, 1, 3] if visible else [2, 1]
            sc['action']['freshness']['refreshedIndices'] = expected
            self.assertTrue(panels.audit(raw(r, s, panel='clipboard'), 'editor', 'clipboard')['valid'])
            sc['action']['freshness']['refreshedIndices'] = [2, 1] if visible else [2, 1, 3]
            self.rejects(r, s, panel='clipboard')

    def test_emoji_actions_remain_valid_without_clipboard_freshness(self):
        for field in panels.FIELDS:
            r, s = fixtures(field=field)
            self.assertTrue(all('freshness' not in stage['screen'].get('action', {}) for stage in s))
            self.assertTrue(panels.audit(raw(r, s, field), field, 'emoji')['valid'])

    def test_accessibility_focused_boolean_required_for_clipboard_but_legacy_emoji_can_omit(self):
        r, stages = fixtures(panel='clipboard', opt_in=True)
        for i, stage in enumerate(stages):
            for j in range(len(stage['screen']['nodes'])):
                for bad in ('missing', None, 0, 1, 'true'):
                    changed = copy.deepcopy(stages)
                    n = changed[i]['screen']['nodes'][j]
                    if bad == 'missing':
                        del n['accessibilityFocused']
                    else:
                        n['accessibilityFocused'] = bad
                    with self.subTest(stage=stage['stage'], node=j, bad=bad):
                        self.rejects(r, changed, panel='clipboard')
        r, s = fixtures()
        for stage in s:
            for n in stage['screen']['nodes']:
                del n['accessibilityFocused']
        self.assertTrue(panels.audit(raw(r, s), 'editor', 'emoji')['valid'])
        s[0]['screen']['nodes'][0]['accessibilityFocused'] = 1
        self.rejects(r, s)

    def test_focus_enable_is_one_accepted_64_action_with_refresh(self):
        for mutation in ('input_focus', 'click', 'clear_focus', 'refused', 'repeated', 'missing_refresh', 'stale'):
            r, s = fixtures(panel='clipboard', opt_in=True)
            sc = next(x['screen'] for x in s if x['stage'] == 'clipboard_focus_enable')
            self.assertFalse(sc['nodes'][1]['accessibilityFocused'])
            action = sc['action']
            if mutation in ('input_focus', 'click', 'clear_focus'):
                action_id = {'input_focus': 1, 'click': 16, 'clear_focus': 128}[mutation]
                action['actionId'] = action_id
                sc['nodes'][1]['actions'] = [action_id]
            elif mutation == 'refused':
                action['accepted'] = False
            elif mutation == 'repeated':
                action['attempts'] = 2
            elif mutation == 'missing_refresh':
                del action['freshness']
            else:
                action['freshness']['matched'] = False
                action['attempts'] = 0
                action.pop('accepted')
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_enable_click_requires_focused_label_sources_and_target(self):
        for index in (1, 2):
            r, s = fixtures(panel='clipboard', opt_in=True)
            sc = next(x['screen'] for x in s if x['stage'] == 'clipboard_enable')
            sc['nodes'][index]['accessibilityFocused'] = False
            self.assertTrue(panels._action(sc, *panels.ACTIONS['clipboard_enable'], require_freshness=True))
            self.rejects(r, s, panel='clipboard')
        # Native header's label and actionable target can be the same node.
        r, s = fixtures(panel='clipboard', opt_in=True)
        for name in ('clipboard_focus_enable', 'clipboard_enable'):
            sc = next(x['screen'] for x in s if x['stage'] == name)
            sc['nodes'][2]['actions'] = [panels.ACTIONS[name][1]]
            sc['nodes'][1]['accessibilityFocused'] = False
            sc['action']['actionIndex'] = 2
            sc['action']['freshness']['refreshedIndices'] = [2]
        self.assertTrue(panels.audit(raw(r, s, panel='clipboard'), 'editor', 'clipboard')['valid'])

    def test_focus_then_location_stages_cannot_be_omitted_duplicated_or_reordered(self):
        for name in ('clipboard_focus_enable', 'clipboard_post_enable_location'):
            for mutation in ('missing', 'duplicate', 'swapped', 'without_opt_in'):
                r, s = fixtures(panel='clipboard', opt_in=mutation != 'without_opt_in')
                if mutation == 'without_opt_in':
                    s.insert(2, dict(stage=name, status='observed', screen=screen(name)))
                else:
                    i = next(i for i, x in enumerate(s) if x['stage'] == name)
                    if mutation == 'missing':
                        s.pop(i)
                    elif mutation == 'duplicate':
                        s.insert(i, copy.deepcopy(s[i]))
                    else:
                        s[i], s[i + 1] = s[i + 1], s[i]
                for sequence, stage in enumerate(s):
                    stage['sequence'] = sequence
                r['panelStageCount'] = len(s)
                with self.subTest(stage=name, mutation=mutation):
                    self.rejects(r, s, panel='clipboard')

    def test_post_enable_branch_boolean_is_present_only_after_opt_in(self):
        for bad in ('missing', None, 0, 1, 'true', []):
            r, s = fixtures(panel='clipboard', opt_in=True)
            if bad == 'missing':
                del r['optInReopenRequired']
            else:
                r['optInReopenRequired'] = bad
            self.rejects(r, s, panel='clipboard')
        for panel in panels.TEXT:
            for value in (False, True, None):
                r, s = fixtures(panel=panel)
                r['optInReopenRequired'] = value
                self.rejects(r, s, panel=panel)

    def test_post_enable_location_proves_exact_branch_and_toolbar(self):
        for field in panels.FIELDS:
            for reopen in (False, True):
                for cleanup in (False, True):
                    r, s = fixtures(field, 'clipboard', opt_in=True, cleanup_reopen=cleanup, opt_in_reopen=reopen)
                    self.assertTrue(panels.audit(raw(r, s, field, 'clipboard'), field, 'clipboard')['valid'])
                    sc = next(x for x in s if x['stage'] == 'clipboard_post_enable_location')
                    sc['screen'] = screen('clipboard_post_enable_location', opt_in_reopen=not reopen)
                    self.rejects(r, s, field, 'clipboard')
        for mutation in ('text_only', 'wrong_case', 'partial_label', 'hidden', 'header_present',
                         'disabled_panel', 'action', 'incomplete'):
            r, s = fixtures(panel='clipboard', opt_in=True)
            sc = next(x['screen'] for x in s if x['stage'] == 'clipboard_post_enable_location')
            toolbar = sc['nodes'][1]
            if mutation == 'text_only':
                toolbar['description'], toolbar['text'] = None, 'Clipboard'
            elif mutation == 'wrong_case':
                toolbar['description'] = 'clipboard'
            elif mutation == 'partial_label':
                toolbar['description'] = 'Open Clipboard'
            elif mutation == 'hidden':
                toolbar['visible'] = False
            elif mutation == 'header_present':
                toolbar['text'] = 'Clipboard'
            elif mutation == 'disabled_panel':
                toolbar['text'] = 'Clipboard'
                sc['nodes'][0]['description'] = 'Turn on clipboard.'
            elif mutation == 'action':
                sc['action'] = {'actionId': 16, 'attempts': 1, 'accepted': True}
            else:
                sc['complete'] = False
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_post_enable_in_panel_branch_forbids_unnecessary_reopen(self):
        r, s = fixtures(panel='clipboard', opt_in=True, opt_in_reopen=False)
        i = next(i for i, stage in enumerate(s) if stage['stage'] == 'clipboard_enabled')
        s.insert(i, dict(stage='clipboard_reopen_after_enable', status='observed',
                         screen=screen('clipboard_reopen_after_enable')))
        for sequence, stage in enumerate(s):
            stage['sequence'] = sequence
        r['panelStageCount'] = len(s)
        self.rejects(r, s, panel='clipboard')

    def test_clipboard_enable_requires_period_label_not_old_tutorial_button(self):
        for mutation in ('admission_old_label', 'old_action_selector', 'wrong_node', 'refused', 'repeated'):
            r, s = fixtures(panel='clipboard', opt_in=True)
            stage = next(x for x in s if x['stage'] == 'clipboard_enable')
            sc = stage['screen']
            if mutation == 'admission_old_label':
                s[1]['screen']['nodes'][1]['text'] = 'Turn on Clipboard'
            elif mutation == 'old_action_selector':
                sc['action']['labels'] = ['Turn on clipboard']
                sc['nodes'][2]['text'] = 'Turn on Clipboard'
            elif mutation == 'wrong_node':
                sc['nodes'][2]['text'] = 'Turn on Clipboard'
            elif mutation == 'refused':
                sc['action']['accepted'] = False
            else:
                sc['action']['attempts'] = 2
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_post_enable_reopen_is_mandatory_only_for_opt_in_and_in_order(self):
        for mutation in ('missing', 'duplicate', 'before_enable', 'after_enabled', 'without_opt_in'):
            opt_in = mutation != 'without_opt_in'
            r, s = fixtures(panel='clipboard', opt_in=opt_in)
            if opt_in:
                i = next(i for i, stage in enumerate(s) if stage['stage'] == 'clipboard_reopen_after_enable')
                if mutation == 'missing':
                    s.pop(i)
                elif mutation == 'duplicate':
                    s.insert(i, copy.deepcopy(s[i]))
                else:
                    j = i - 1 if mutation == 'before_enable' else i + 1
                    s[i], s[j] = s[j], s[i]
            else:
                s.insert(2, dict(stage='clipboard_reopen_after_enable', status='observed',
                                 screen=screen('clipboard_reopen_after_enable')))
            # Old receipts cannot pass by forging otherwise consistent stage counts.
            for sequence, stage in enumerate(s):
                stage['sequence'] = sequence
            r['panelStageCount'] = len(s)
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_post_enable_reopen_rejects_visible_header_even_with_valid_action_lineage(self):
        r, s = fixtures(panel='clipboard', opt_in=True)
        sc = next(x['screen'] for x in s if x['stage'] == 'clipboard_reopen_after_enable')
        sc['nodes'][2]['text'] = 'Clipboard'
        self.assertTrue(panels._action(sc, *panels.ACTIONS['clipboard_reopen_after_enable']))
        self.rejects(r, s, panel='clipboard')

    def test_post_enable_reopen_is_one_accepted_clipboard_action_not_toggle_retry(self):
        for mutation in ('toggle_retry', 'repeated', 'refused', 'missing_action', 'incomplete'):
            r, s = fixtures(panel='clipboard', opt_in=True)
            sc = next(x['screen'] for x in s if x['stage'] == 'clipboard_reopen_after_enable')
            if mutation == 'toggle_retry':
                sc['nodes'][2]['description'] = 'Turn on clipboard.'
                sc['action']['labels'] = ['Turn on clipboard.']
            elif mutation == 'repeated':
                sc['action']['attempts'] = 2
            elif mutation == 'refused':
                sc['action']['accepted'] = False
            elif mutation == 'missing_action':
                del sc['action']
            else:
                sc['complete'] = False
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_enabled_panel_state_is_required_in_each_same_action_or_observation_tree(self):
        names = ('clipboard_enabled', 'paste_clipboard_tile', 'clipboard_reopened',
                 'select_owned_clip', 'delete_owned_clip', 'owned_clip_absent')
        for name in names:
            for mutation in ('no_header', 'description_only_header', 'hidden_header', 'no_off',
                             'hidden_off', 'wrong_period_off', 'on_also_visible'):
                r, s = fixtures(panel='clipboard')
                sc = next(x['screen'] for x in s if x['stage'] == name)
                header = next(n for n in sc['nodes'] if n.get('text') == 'Clipboard')
                off = next(n for n in sc['nodes'] if n.get('text') == 'Turn off clipboard')
                if mutation == 'no_header':
                    header['text'] = None
                elif mutation == 'description_only_header':
                    header['text'], header['description'] = None, 'Clipboard'
                elif mutation == 'hidden_header':
                    header['visible'] = False
                elif mutation == 'no_off':
                    off['text'] = None
                elif mutation == 'hidden_off':
                    off['visible'] = False
                elif mutation == 'wrong_period_off':
                    off['text'] = 'Turn off clipboard.'
                else:
                    sc['nodes'].append(node(len(sc['nodes']), 0, 1, 'Turn on clipboard.'))
                    sc['nodes'][0]['childCount'] += 1
                    sc['nodeCount'] += 1
                # All delivered DOM values and accepted action metadata remain valid.
                with self.subTest(stage=name, mutation=mutation):
                    self.rejects(r, s, panel='clipboard')

    def test_clipboard_enabled_and_location_are_mandatory_observations(self):
        for cleanup_reopen in (False, True):
            for name in ('clipboard_enabled', 'clipboard_cleanup_location'):
                for mutation in ('missing', 'duplicate', 'action', 'failed'):
                    r, s = fixtures(panel='clipboard', cleanup_reopen=cleanup_reopen)
                    i = next(i for i, x in enumerate(s) if x['stage'] == name)
                    if mutation == 'missing':
                        s.pop(i)
                    elif mutation == 'duplicate':
                        s.insert(i, copy.deepcopy(s[i]))
                    elif mutation == 'action':
                        s[i]['screen']['action'] = {'actionId': 16, 'attempts': 1, 'accepted': True}
                    else:
                        s[i]['status'] = 'failed'
                    for sequence, stage in enumerate(s):
                        stage['sequence'] = sequence
                    r['panelStageCount'] = len(s)
                    with self.subTest(stage=name, mutation=mutation, cleanup_reopen=cleanup_reopen):
                        self.rejects(r, s, panel='clipboard')

    def test_cleanup_branch_is_proved_by_complete_location_tree(self):
        for cleanup_reopen in (False, True):
            r, s = fixtures(panel='clipboard', cleanup_reopen=cleanup_reopen)
            stage = next(x for x in s if x['stage'] == 'clipboard_cleanup_location')
            stage['screen'] = screen('clipboard_cleanup_location', cleanup_reopen=not cleanup_reopen)
            self.rejects(r, s, panel='clipboard')
        for mutation in ('missing_owned_tile', 'disabled_panel', 'partial_panel_with_menu',
                         'missing_menu', 'hidden_menu', 'incomplete'):
            r, s = fixtures(panel='clipboard', cleanup_reopen=mutation in ('missing_menu', 'hidden_menu'))
            sc = next(x['screen'] for x in s if x['stage'] == 'clipboard_cleanup_location')
            if mutation == 'missing_owned_tile':
                sc['nodes'][2]['text'] = None
            elif mutation in ('disabled_panel', 'partial_panel_with_menu'):
                sc['nodes'][3]['text'] = 'Turn on clipboard.'
                if mutation == 'partial_panel_with_menu':
                    sc['nodes'][0]['description'] = 'Open features menu'
            elif mutation == 'missing_menu':
                sc['nodes'][1]['text'] = 'Other control'
            elif mutation == 'hidden_menu':
                sc['nodes'][1]['visible'] = False
            else:
                sc['complete'] = False
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_cleanup_branch_cannot_omit_or_add_reopen_actions(self):
        for cleanup_reopen in (False, True):
            r, s = fixtures(panel='clipboard', cleanup_reopen=cleanup_reopen)
            if cleanup_reopen:
                s = [x for x in s if x['stage'] not in ('reopen_features_menu', 'reopen_clipboard_panel')]
            else:
                i = next(i for i, x in enumerate(s) if x['stage'] == 'clipboard_reopened')
                s[i:i] = [dict(stage=name, status='observed', screen=screen(name))
                          for name in ('reopen_features_menu', 'reopen_clipboard_panel')]
            for sequence, stage in enumerate(s):
                stage['sequence'] = sequence
            r['panelStageCount'] = len(s)
            self.rejects(r, s, panel='clipboard')

    def test_old_sticker_and_tab_routes_cannot_claim_new_panel_path(self):
        for mutation in ('old_names', 'sticker_selector', 'tab_action'):
            r, s = fixtures()
            if mutation == 'old_names':
                s[0]['stage'], s[1]['stage'] = 'open_expression_panel', 'select_emoji_tab'
            elif mutation == 'sticker_selector':
                sc = s[0]['screen']
                sc['nodes'][2]['text'] = 'Sticker Keyboard'
                sc['action']['labels'] = ['Sticker Keyboard']
            else:
                s[1]['screen'] = screen('open_emoji_panel')
                s[1]['screen']['nodes'][2]['text'] = 'Emoji'
                s[1]['screen']['action']['labels'] = ['Emoji', 'Emojis', 'Emoji Keyboard']
            with self.subTest(mutation=mutation):
                self.rejects(r, s)

    def test_emoji_readiness_requires_visible_exact_tile_and_no_action(self):
        for label in ('grinning face', '😀'):
            r, s = fixtures(); s[1]['screen']['nodes'][1]['text'] = label
            self.assertTrue(panels.audit(raw(r, s), 'editor', 'emoji')['valid'])
        for mutation in ('missing', 'toolbar', 'tab', 'wrong_emoji', 'partial', 'invisible', 'action'):
            r, s = fixtures(); sc = s[1]['screen']
            if mutation == 'invisible':
                sc['nodes'][1]['visible'] = False
            elif mutation == 'action':
                sc['action'] = {'actionId': 16, 'attempts': 1, 'accepted': True}
            else:
                sc['nodes'][1]['text'] = {'missing': None, 'toolbar': 'Emoji button',
                    'tab': 'Emoji', 'wrong_emoji': '🙂', 'partial': 'grinning face extra'}[mutation]
            with self.subTest(mutation=mutation):
                self.rejects(r, s)

    def test_clipboard_reopen_stages_cannot_be_skipped_reordered_or_repeated(self):
        names = ('reopen_features_menu', 'reopen_clipboard_panel', 'clipboard_reopened')
        for opt_in in (False, True):
            for mutation in names + ('all_missing', 'swapped', 'duplicate'):
                r, s = fixtures(panel='clipboard', opt_in=opt_in)
                if mutation in names or mutation == 'all_missing':
                    missing = names if mutation == 'all_missing' else (mutation,)
                    s = [stage for stage in s if stage['stage'] not in missing]
                else:
                    i = next(i for i, stage in enumerate(s) if stage['stage'] == names[0])
                    if mutation == 'swapped':
                        s[i], s[i + 1] = s[i + 1], s[i]
                    else:
                        s.insert(i, copy.deepcopy(s[i]))
                # Even a self-consistent forged count/sequence cannot omit the contract.
                for i, stage in enumerate(s):
                    stage['sequence'] = i
                r['panelStageCount'] = len(s)
                with self.subTest(opt_in=opt_in, mutation=mutation):
                    self.rejects(r, s, panel='clipboard')

    def test_clipboard_reopened_needs_header_and_owned_visible_tile_without_action(self):
        for mutation in ('missing_header', 'hidden_header', 'missing_tile', 'hidden_tile', 'wrong_tile', 'action'):
            r, s = fixtures(panel='clipboard')
            sc = next(stage['screen'] for stage in s if stage['stage'] == 'clipboard_reopened')
            if mutation == 'missing_header':
                sc['nodes'][1]['text'] = None
            elif mutation == 'hidden_header':
                sc['nodes'][1]['visible'] = False
            elif mutation == 'missing_tile':
                sc['nodes'][2]['text'] = None
            elif mutation == 'hidden_tile':
                sc['nodes'][2]['visible'] = False
            elif mutation == 'wrong_tile':
                sc['nodes'][2]['text'] = 'unowned clip'
            else:
                sc['action'] = {'actionId': 16}
            with self.subTest(mutation=mutation):
                self.rejects(r, s, panel='clipboard')

    def test_clipboard_reopen_actions_require_exact_single_accepted_lineage(self):
        for name in ('reopen_features_menu', 'reopen_clipboard_panel'):
            for mutation in ('wrong_selector', 'missing_action', 'refused', 'repeated', 'wrong_action'):
                r, s = fixtures(panel='clipboard')
                sc = next(stage['screen'] for stage in s if stage['stage'] == name)
                if mutation == 'wrong_selector':
                    sc['nodes'][2]['text'] = 'Paste'
                    sc['action']['labels'] = ['Paste']
                elif mutation == 'missing_action':
                    del sc['action']
                elif mutation == 'refused':
                    sc['action']['accepted'] = False
                elif mutation == 'repeated':
                    sc['action']['attempts'] = 2
                else:
                    sc['nodes'][1]['actions'] = [32768]
                    sc['action']['actionId'] = 32768
                with self.subTest(stage=name, mutation=mutation):
                    self.rejects(r, s, panel='clipboard')

    def test_restore_error_cannot_hide_behind_verified(self):
        r, s = fixtures()
        r['automationRestore']['verificationErrorType'] = 'AssertionError'
        self.rejects(r, s)

    def test_exact_method_success_and_single_result(self):
        r, s = fixtures(); output = raw(r, s); result_record = record(panels._framing.KEY, r)
        for changed in (output.replace(panels.METHODS['editor', 'emoji'], panels.METHODS['textarea', 'emoji']),
                        output.replace(panels._framing.CLASS, 'wrong.Class'), output.replace('numtests=1', 'numtests=2'),
                        output.replace(status('editor', 'emoji', 0), status('editor', 'emoji', -2)),
                        output.replace(status('editor', 'emoji', 0), status('editor', 'emoji', -3)),
                        output.replace(result_record, ''), output.replace(result_record, result_record * 2),
                        result_record + output.replace(result_record, ''),
                        output.replace(result_record, '') + result_record,
                        output.replace('INSTRUMENTATION_CODE: -1\n', ''),
                        output + 'INSTRUMENTATION_CODE: -1\n', output + 'FAILURES!!!\n'):
            self.assertFalse(panels.audit(changed, 'editor', 'emoji')['valid'])

    def test_stages_bound_to_active_method_before_result_with_code_two(self):
        r, s = fixtures(); output = raw(r, s); first = record(panels.STAGE_KEY, s[0])
        for changed in (first + output.replace(first, ''), output.replace(first, '') + first,
                        output.replace(first, '').replace(status('editor', 'emoji', 0), first + status('editor', 'emoji', 0)),
                        output.replace(first, 'INSTRUMENTATION_STATUS: class=wrong.Class\n' + first),
                        output.replace(first, first.replace('STATUS_CODE: 2', 'STATUS_CODE: 0')),
                        output + first.split('INSTRUMENTATION_STATUS_CODE:')[0]):
            self.assertFalse(panels.audit(changed, 'editor', 'emoji')['valid'])

    def test_missing_duplicate_reordered_and_unobserved_stages(self):
        r, s = fixtures()
        for changed in (s[:-1], s + [s[-1]], [s[1], s[0], s[2]]):
            self.rejects(r, changed)
        for key, value in (('sequence', True), ('sequence', 8), ('status', 'failed'), ('stage', 'menu_only'),
                           ('failureType', 'Error'), ('truncated', True), ('screen', None)):
            changed = copy.deepcopy(s); changed[0][key] = value
            self.rejects(r, changed)

    def test_malformed_duplicate_json_stage_and_result_fail_closed(self):
        r, s = fixtures(); output = raw(r, s)
        for key, data in ((panels.STAGE_KEY, s[0]), (panels._framing.KEY, r)):
            original = record(key, data)
            for body in ('{', '[]', 'null', '{"x":NaN}', '[' * 1100 + ']' * 1100,
                         json.dumps(data)[:-1] + ', "status":"failed", "status":"observed"}'):
                changed = output.replace(original, f'INSTRUMENTATION_STATUS: {key}={body}\nINSTRUMENTATION_STATUS_CODE: 2\n')
                self.assertFalse(panels.audit(changed, 'editor', 'emoji')['valid'])
            changed = output.replace(original, original.split('INSTRUMENTATION_STATUS_CODE:')[0] + original)
            self.assertFalse(panels.audit(changed, 'editor', 'emoji')['valid'])

    def test_input_cannot_be_substituted_by_menu_paste_or_text_injection(self):
        for panel in panels.TEXT:
            for key, value in (('webTextInjection', True), ('axPasteUsed', True), ('manualConnections', 1)):
                r, s = fixtures(panel=panel); r[key] = value
                self.rejects(r, s, panel=panel)
            stage_name = 'insert_emoji' if panel == 'emoji' else 'paste_clipboard_tile'
            for action_id in (32768, 2097152, 32, True):
                r, s = fixtures(panel=panel)
                stage = next(x for x in s if x['stage'] == stage_name)
                stage['screen']['action']['actionId'] = action_id
                stage['screen']['nodes'][1]['actions'] = [action_id]
                self.rejects(r, s, panel=panel)
            r, s = fixtures(panel=panel)
            stage = next(x for x in s if x['stage'] == stage_name)
            stage['screen']['nodes'][2]['text'] = 'Emoji' if panel == 'emoji' else 'Paste'
            self.rejects(r, s, panel=panel)

    def test_action_requires_unique_complete_label_to_nearest_ancestor(self):
        for mutation in ('wrong_parent', 'missing_action', 'disabled', 'invisible', 'extra_match', 'omit_match', 'wrong_labels', 'wrong_index', 'multiple_attempts', 'refused'):
            r, s = fixtures(); sc = s[-1]['screen']; action = sc['action']
            if mutation == 'wrong_parent':
                action['actionIndex'] = 0; sc['nodes'][0]['actions'] = [16]
            elif mutation == 'missing_action':
                sc['nodes'][1]['actions'] = []
            elif mutation in ('disabled', 'invisible'):
                sc['nodes'][1]['enabled' if mutation == 'disabled' else 'visible'] = False
            elif mutation == 'extra_match':
                sc['nodes'][0]['text'] = 'grinning face'; sc['nodes'][0]['actions'] = [16]
                action['labelIndices'] = [0, 2]
            elif mutation == 'omit_match':
                action['labelIndices'] = []
            elif mutation == 'wrong_labels':
                action['labels'] = ['Emoji']
            elif mutation == 'wrong_index':
                action['actionIndex'] = True
            elif mutation == 'multiple_attempts':
                action['attempts'] = 2
            else:
                action['accepted'] = False
            with self.subTest(mutation=mutation):
                self.rejects(r, s)

    def test_shared_actionable_ancestor_for_multiple_matching_labels_is_valid(self):
        r, s = fixtures(); sc = s[-1]['screen']
        sc['nodes'][1]['childCount'] = 2
        sc['nodes'].append(node(3, 1, 2, '😀'))
        sc['nodeCount'] = 4; sc['action']['labelIndices'] = [2, 3]
        self.assertTrue(panels.audit(raw(r, s), 'editor', 'emoji')['valid'])

    def test_complete_tree_topology_bounds_and_identity(self):
        for key, value in (('complete', False), ('truncated', True), ('windowId', -1), ('nodeCount', 2),
                           ('treeBytes', 131073), ('queryElapsedMs', 12001), ('polls', 0), ('incompletePolls', 1)):
            r, s = fixtures(); s[0]['screen'][key] = value
            self.rejects(r, s)
        for key, value in (('parent', 2), ('depth', 33), ('childCount', 1), ('index', True),
                           ('text', 'x' * 257), ('actions', [16, 16]), ('windowId', 999),
                           ('package', 'other.package'), ('unknown', '\ud800')):
            r, s = fixtures(); s[0]['screen']['nodes'][2][key] = value
            self.rejects(r, s)
        r, s = fixtures(); sc = s[0]['screen']; sc.update(polls=2, incompletePolls=1,
            navigationObservations=[dict(poll=1, visitedNodes=1, elapsedMs=0, complete=False)])
        self.assertTrue(panels.audit(raw(r, s), 'editor', 'emoji')['valid'])

    def test_clipboard_cleanup_admission_and_history_absence(self):
        for key in ('clipboardInitiallyEmpty', 'clipboardWritten', 'clipboardCleared', 'clipboardEmptyAfter', 'ownedHistoryTileRemoved'):
            r, s = fixtures(panel='clipboard'); r[key] = False
            self.rejects(r, s, panel='clipboard')
        r, s = fixtures(panel='clipboard'); r['clipboardOptInRequired'] = True
        self.rejects(r, s, panel='clipboard')
        r, s = fixtures(panel='clipboard', opt_in=True); s[1]['screen']['nodes'][1]['text'] = 'Clipboard'
        self.rejects(r, s, panel='clipboard')
        for mutation in ('tile_remains', 'missing_panel', 'unexpected_action'):
            r, s = fixtures(panel='clipboard'); sc = s[-1]['screen']
            if mutation == 'tile_remains':
                sc['nodes'][0]['description'] = panels.TEXT['clipboard']
            elif mutation == 'missing_panel':
                sc['nodes'][1]['text'] = 'Other page'
            else:
                sc['action'] = {'actionId': 16}
            self.rejects(r, s, panel='clipboard')
        r, s = fixtures(); r['ownedHistoryTileRemoved'] = True
        self.rejects(r, s)

    def test_dom_identity_utf16_empty_admission_and_delivery(self):
        for field in panels.FIELDS:
            for panel in panels.TEXT:
                for i in range(5):
                    for key, value in (('fieldId', 'wrong'), ('activeField', False), ('documentFocused', False),
                                       ('otherFieldEmpty', False), ('otherFieldEvents', 1), ('valueTruncated', True),
                                       ('selectionEnd', -1), ('valueLength', 1), ('focusout', 1), ('submitCount', 1)):
                        r, s = fixtures(field, panel); r['states'][i]['dom'][key] = value
                        self.rejects(r, s, field, panel)
                for i in (0, 1, 2):
                    r, s = fixtures(field, panel); r['states'][i]['dom']['inputs'] = 1 if i < 2 else 0
                    self.rejects(r, s, field, panel)
                r, s = fixtures(field, panel); r['states'][2]['dom']['value'] = 'menu opened'
                self.rejects(r, s, field, panel)

    def test_dom_missing_reordered_wrong_type_or_changed_counters(self):
        for i in range(5):
            for key in panels.COUNTERS + ('selectionStart', 'selectionEnd', 'fieldKind', 'value'):
                r, s = fixtures(); del r['states'][i]['dom'][key]
                self.rejects(r, s)
            for key in panels.COUNTERS:
                for bad in (True, -1, 1.0):
                    r, s = fixtures(); r['states'][i]['dom'][key] = bad
                    self.rejects(r, s)
        for i in (3, 4):
            for key in panels.COUNTERS:
                r, s = fixtures(); r['states'][i]['dom'][key] += 1
                self.rejects(r, s)
        for mutation in ('missing', 'duplicate', 'swapped', 'null_dom'):
            r, s = fixtures()
            if mutation == 'missing': r['states'].pop()
            elif mutation == 'duplicate': r['states'][2] = r['states'][1]
            elif mutation == 'swapped': r['states'][0], r['states'][1] = r['states'][1], r['states'][0]
            else: r['states'][0]['dom'] = None
            self.rejects(r, s)

    def test_cleanup_primary_failure_and_restore_cannot_be_hidden(self):
        for key, value in (('status', 'failed'), ('failureType', 'Error'), ('cleanupFailureType', 'Error'),
                           ('automationRestore', {}), ('automationRestore', {'verified': False}),
                           ('automationRestore', {'verified': True, 'errorType': 'Error'}),
                           ('privatePreferencesRestored', True), ('disposableAvdRequired', False)):
            r, s = fixtures(); r[key] = value
            self.rejects(r, s)

    def test_arguments_and_receipt_caps(self):
        r, s = fixtures(); output = raw(r, s)
        for field, panel in (('composer', 'emoji'), ('editor', 'paste'), (None, 'emoji'), ([], 'clipboard')):
            self.assertFalse(panels.audit(output, field, panel)['valid'])
        for bad in (None, [], '\ud800', 'x' * (8 * 1024 * 1024 + 1)):
            self.assertFalse(panels.audit(bad, 'editor', 'emoji')['valid'])
        r, s = fixtures(); r['unknown'] = 'x' * (32 * 1024)
        self.rejects(r, s)
        r, s = fixtures(); s[0]['unknown'] = 'x' * (192 * 1024)
        self.rejects(r, s)

    def test_existing_editing_parser_is_not_reconfigured(self):
        spec = importlib.util.spec_from_file_location('independent_editing', Path(__file__).with_name('gboard-editing-results.py'))
        original = importlib.util.module_from_spec(spec); spec.loader.exec_module(original)
        self.assertEqual(original.KEY, 'gboard_traditional_chinese')
        self.assertEqual(original.MAX_RECEIPT_BYTES, 440 * 1024)

    def test_post_refusal_snapshot_never_replaces_failed_action(self):
        for field in panels.FIELDS:
            r, s = fixtures(field, 'clipboard', opt_in=True)
            stage = next(x for x in s if x['stage'] == 'clipboard_enable')
            stage['screen']['action']['accepted'] = False
            diagnostic = dict(stage='clipboard_enable', sequence=stage['sequence'],
                              accepted=False, originalFailureRetained=True, additionalActions=0,
                              status='observed', snapshot=screen('clipboard_enabled'))
            output = raw(r, s, field, 'clipboard').replace(
                status(field, 'clipboard', 0),
                record('gboard_panel_post_action', diagnostic) + status(field, 'clipboard', 0))
            self.assertFalse(panels.audit(output, field, 'clipboard')['valid'])

    def test_post_refusal_snapshot_never_replaces_history_cleanup(self):
        r, s = fixtures('textarea', 'clipboard')
        r.update(status='failed', failurePhase='select_owned_clip', ownedHistoryTileRemoved=False)
        index = next(i for i, x in enumerate(s) if x['stage'] == 'select_owned_clip')
        s = s[:index + 1]
        s[-1]['screen']['action']['accepted'] = False
        diagnostic = dict(stage='select_owned_clip', sequence=index, accepted=False,
                          originalFailureRetained=True, additionalActions=0,
                          status='observed', snapshot=screen('owned_clip_absent'))
        output = raw(r, s, 'textarea', 'clipboard').replace(
            status('textarea', 'clipboard', 0),
            record('gboard_panel_post_action', diagnostic) + status('textarea', 'clipboard', -2))
        self.assertFalse(panels.audit(output, 'textarea', 'clipboard')['valid'])


if __name__ == '__main__':
    unittest.main()
