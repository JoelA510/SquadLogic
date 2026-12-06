import { useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';
import DesktopArchiveReview from './DesktopArchiveReview.jsx';

export default function DesktopLeagueFiles({ archive, league, profile, onImported }) {
  const [mode, setMode] = useState(null);
  const [password, setPassword] = useState('');
  const [repeat, setRepeat] = useState('');
  const [preview, setPreview] = useState(null);
  const [step, setStep] = useState('review');
  const [operationId, setOperation] = useState('');
  const [chosen, setChosen] = useState([]);
  const [copyName, setCopyName] = useState('');
  const [message, setMessage] = useState('');
  const action = useDesktopAction();
  function reset(next = null) {
    setPassword('');
    setRepeat('');
    setPreview(null);
    setStep('review');
    setOperation(crypto.randomUUID());
    setChosen([]);
    setCopyName('');
    setMode(next);
    action.clearError();
  }
  function open(next) {
    setMessage('');
    reset(next);
  }
  function cancel() {
    if (action.busy) return;
    if (!preview) {
      reset();
      return;
    }
    void action.run(async () => {
      await archive({ type: 'cancel', previewId: preview.previewId });
      reset();
    });
  }
  function selectFile(event) {
    event.preventDefault();
    void action.run(async () => {
      if (mode === 'export' && password !== repeat)
        throw new Error('The archive passphrases must match.');
      const response = await archive(
        mode === 'export'
          ? { type: 'export', leagueId: league.id, passphrase: password }
          : {
              type: 'preview',
              mode,
              passphrase: password,
              ...(mode === 'update' ? { leagueId: league.id } : {}),
            }
      );
      if (response.status === 'canceled') return;
      if (mode === 'export') {
        setMessage(
          'Saved ' +
            response.fileName +
            ' · ' +
            response.byteLength.toLocaleString() +
            ' bytes · SHA-256 ' +
            response.sha256 +
            (response.warning ? ' · ' + response.warning : '')
        );
        reset();
        return;
      }
      if (mode === 'update' && response.baseRevision !== league.revision) {
        await archive({ type: 'cancel', previewId: response.previewId });
        throw new Error(
          'This league changed. Close the file dialog, reopen the league and preview the archive against its current revision.'
        );
      }
      setPreview(response);
      setPassword('');
      setRepeat('');
    });
  }
  function apply() {
    void action.run(async () => {
      const result = await archive({
        type: 'confirm',
        previewId: preview.previewId,
        operationId,
        overrides: chosen,
        ...(mode === 'copy' && copyName.trim() ? { copyName: copyName.trim() } : {}),
      });
      if (mode === 'update' && result.leagueId !== league.id)
        throw new Error(
          'The archive receipt identified another league. Reopen the destination to check its records.'
        );
      const note =
        result.applied +
        (result.applied === 1 ? ' change imported · ' : ' changes imported · ') +
        result.kept +
        ' kept';
      reset();
      setMessage(note);
      onImported(result.leagueId, note);
    });
  }
  return (
    <>
      <p>
        An encrypted league file backs up your league or transfers it to another PC. The recipient
        needs the file and its passphrase.
      </p>
      <div className="local-actions">
        {league && (
          <Button variant="secondary" onClick={() => open('export')}>
            Export league file
          </Button>
        )}
        <Button variant="secondary" onClick={() => open(league ? 'update' : 'copy')}>
          {league ? 'Merge a file into this league' : 'Open league file as a copy'}
        </Button>
      </div>
      {message && <p role="status">{message}</p>}
      {mode && (
        <Modal
          open
          title={
            mode === 'export'
              ? 'Export ' + league.name
              : mode === 'copy'
                ? 'Open an independent league copy'
                : 'Update ' + league.name + ' from a league file'
          }
          onClose={cancel}
        >
          {preview ? (
            <DesktopArchiveReview
              copyName={copyName}
              changeCopyName={(value) => {
                setCopyName(value);
                setOperation(crypto.randomUUID());
              }}
              preview={preview}
              mode={mode}
              destination={league?.displayName ?? league?.name ?? preview.source.leagueName}
              profile={profile}
              chosen={chosen}
              setChosen={(values) => {
                setChosen(values);
                setOperation(crypto.randomUUID());
              }}
              step={step}
              setStep={setStep}
              busy={action.busy}
              onApply={apply}
              onCancel={cancel}
            />
          ) : (
            <form onSubmit={selectFile} className="local-fields">
              <fieldset className="local-fields" disabled={action.busy}>
                {mode === 'export' ? (
                  <p>
                    Choose a passphrase for the recipient. Opening the league file requires this
                    passphrase.
                  </p>
                ) : (
                  <p>
                    Enter the file’s passphrase, then choose the league file in Windows to preview
                    it.
                  </p>
                )}
                <label>
                  Archive passphrase
                  <input
                    type="password"
                    required
                    minLength={12}
                    maxLength={128}
                    autoComplete={mode === 'export' ? 'new-password' : 'off'}
                    value={password}
                    onChange={(e) => {
                      setPassword(e.target.value);
                      action.clearError();
                    }}
                  />
                </label>
                {mode === 'export' && (
                  <label>
                    Confirm archive passphrase
                    <input
                      type="password"
                      required
                      minLength={12}
                      maxLength={128}
                      autoComplete="new-password"
                      value={repeat}
                      onChange={(e) => {
                        setRepeat(e.target.value);
                        action.clearError();
                      }}
                    />
                  </label>
                )}
                <div className="local-actions">
                  <Button type="submit">
                    {mode === 'export' ? 'Choose where to save' : 'Choose file to preview'}
                  </Button>
                  <Button variant="ghost" onClick={cancel}>
                    Cancel
                  </Button>
                </div>
              </fieldset>
            </form>
          )}
          {action.error && <p role="alert">{action.error}</p>}
        </Modal>
      )}
    </>
  );
}
