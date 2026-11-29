import { useEffect, useState } from 'react';
import Modal from '../ui/Modal.jsx';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopLeagueAccess({ league, client, onClose, onSaved }) {
  const [access, setAccess] = useState(null);
  const [selected, setSelected] = useState('');
  const [review, setReview] = useState(null);
  const [readError, setReadError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const action = useDesktopAction();
  useEffect(() => {
    let current = true;
    client
      .readLocalAccess(league.id)
      .then((result) => {
        if (result.revision !== league.revision)
          throw Error('The league changed. Reopen it to see current access.');
        if (current) {
          setAccess(result);
          setReadError('');
        }
      })
      .catch((cause) => {
        if (current) setReadError(cause.message || 'Could not read local access.');
      });
    return () => {
      current = false;
    };
  }, [league.id, league.revision, client, attempt]);
  const profiles = access?.profiles ?? [];
  const label = (p) =>
    profiles.some((v) => v.id !== p.id && v.name === p.name) ? p.name + ' · ' + p.id : p.name;
  const person = profiles.find((p) => p.id === selected);
  async function preview() {
    const change = person.granted ? 'revoke' : 'grant';
    const result = await client.previewLocalAccess(league.id, access.revision, person.id, change);
    if (result.profileName !== person.name)
      throw Error('The selected profile changed. Reopen local league access.');
    setReview({ result, operation: crypto.randomUUID() });
  }
  function confirm() {
    void action.run(async () => {
      const { change, profileId, previewToken } = review.result;
      await client.applyLocalAccess(
        league.id,
        access.revision,
        profileId,
        change,
        previewToken,
        review.operation
      );
      onSaved(change === 'grant' ? 'Local league access granted.' : 'Local league access removed.');
    });
  }
  return (
    <Modal
      open
      title={'Local access to ' + league.name}
      onClose={() => {
        if (!action.busy) onClose();
      }}
    >
      {readError ? (
        <>
          <p role="alert">{readError}</p>
          <Button
            variant="secondary"
            onClick={() => {
              setReadError('');
              setAttempt((n) => n + 1);
            }}
          >
            Retry
          </Button>
        </>
      ) : !access ? (
        <p role="status">Reading local profiles…</p>
      ) : review ? (
        <>
          <p>
            {review.result.change === 'grant'
              ? 'Allow ' +
                label(person) +
                ' to open and edit this league from their own profile on this PC?'
              : 'Remove ' + label(person) + '’s access to this league on this PC?'}
          </p>
          {review.result.change === 'revoke' && (
            <p>Any independent league files they already exported stay in their possession.</p>
          )}
          <Button disabled={action.busy} onClick={confirm}>
            {review.result.change === 'grant' ? 'Confirm grant' : 'Confirm removal'}
          </Button>
          <Button variant="secondary" disabled={action.busy} onClick={() => setReview(null)}>
            Back
          </Button>
        </>
      ) : (
        <>
          <h3>Profiles with access</h3>
          <ul>
            {profiles
              .filter((p) => p.granted)
              .map((p) => (
                <li key={p.id}>
                  {label(p)} · {p.id === access.ownerId ? 'Owner' : 'Can edit'}
                </li>
              ))}
          </ul>
          {access.role === 'owner' && profiles.some((p) => p.id !== access.ownerId) ? (
            <>
              <label>
                Local profile
                <select
                  value={selected}
                  disabled={action.busy}
                  onChange={(e) => {
                    setSelected(e.target.value);
                    action.clearError();
                  }}
                >
                  <option value="">Choose a profile</option>
                  {profiles
                    .filter((p) => p.id !== access.ownerId)
                    .map((p) => (
                      <option key={p.id} value={p.id}>
                        {label(p)}
                      </option>
                    ))}
                </select>
              </label>
              {person && !person.enrolled && !person.granted && (
                <p>Open {label(person)} once on this PC to enable league sharing.</p>
              )}
              <Button
                disabled={!person || (!person.enrolled && !person.granted) || action.busy}
                onClick={() => void action.run(preview)}
              >
                {person?.granted ? 'Review access removal' : 'Review access grant'}
              </Button>
            </>
          ) : (
            <p>
              {access.role === 'owner'
                ? 'Create another local profile from the profile picker to share this league.'
                : 'The league owner manages local access.'}
            </p>
          )}
        </>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </Modal>
  );
}
