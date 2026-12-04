'use strict';

const { contextBridge, ipcRenderer } = require('electron');

const invoke = (channel, ...args) => ipcRenderer.invoke(channel, ...args);

contextBridge.exposeInMainWorld('sessionApp', {
  loadSettings: () => invoke('settings:load'),
  saveSettings: (values, revision) => invoke('settings:save', values, revision),
  previewImpact: (mode, values) => invoke('workflow:preview', mode, values),
  prepareWorkflow: (mode) => invoke('workflow:prepare', mode),
  launchWorkflow: (payload) => invoke('workflow:launch', payload),
  cancelWorkflow: (token) => invoke('workflow:cancel', token),
  getWorkflowStatus: () => invoke('workflow:status'),
  onWorkflowStatus: (callback) => {
    const listener = (_event, status) => callback(status);
    ipcRenderer.on('workflow:status', listener);
    return () => ipcRenderer.removeListener('workflow:status', listener);
  },
  onCloseRequested: (callback) => {
    const listener = () => callback();
    ipcRenderer.on('app:request-close', listener);
    return () => ipcRenderer.removeListener('app:request-close', listener);
  },
  closeReady: () => ipcRenderer.send('app:close-ready'),
  closeCancelled: () => ipcRenderer.send('app:close-cancelled')
});
