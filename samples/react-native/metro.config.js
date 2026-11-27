// The package is ../../react-native, linked into node_modules: Metro watches it there, and resolves
// what it imports — react-native, React Native Firebase — from this app, so there is one copy of each.
const path = require('node:path');
const { getDefaultConfig } = require('expo/metro-config');

const config = getDefaultConfig(__dirname);
config.watchFolders = [path.resolve(__dirname, '../../react-native')];
config.resolver.nodeModulesPaths = [path.resolve(__dirname, 'node_modules')];
module.exports = config;
