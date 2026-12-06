import React from 'react';
import PropTypes from 'prop-types';
import { useNavigate } from 'react-router-dom';
import { useSetupProgress } from '../../hooks/useSetupProgress.js';

import SetupChecklistView from './SetupChecklistView.jsx';

/**
 * Resumable Season Setup checklist. Completion is derived from live data
 * (useSetupProgress), so jumping between steps never resets anything —
 * the deliberate opposite of the old destructive wizard.
 */
export default function SetupChecklist({ onNavigate = undefined }) {
  const navigate = useNavigate();
  const progress = useSetupProgress();

  const go = (route) => {
    navigate(route);
    onNavigate?.(route);
  };

  return <SetupChecklistView progress={progress} onNavigate={go} />;
}

SetupChecklist.propTypes = {
  onNavigate: PropTypes.func,
};
