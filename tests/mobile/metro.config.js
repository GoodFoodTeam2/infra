// Build web de l'app mobile pour les tests de release (copié dans front-mobile au moment du
// build, jamais livré). Deux modules natifs n'ont pas de version web et sont remplacés par
// ceux de release-tests-stubs/ :
//   - @stripe/stripe-react-native : le paiement passe par le prestataire simulé de la
//     Commande (pas de feuille de paiement Stripe). Ce module charge aussi web-alert.js :
//     Alert.alert, sans effet sur le web, devient une confirmation du navigateur ;
//   - expo-secure-store : la session est gardée dans le localStorage.
const path = require('node:path');
const { getDefaultConfig } = require('expo/metro-config');

const config = getDefaultConfig(__dirname);
const stubs = {
  '@stripe/stripe-react-native': path.join(__dirname, 'release-tests-stubs', 'stripe.js'),
  'expo-secure-store': path.join(__dirname, 'release-tests-stubs', 'secure-store.js'),
};
const resolveRequest = config.resolver.resolveRequest;
config.resolver.resolveRequest = (context, moduleName, platform) => {
  if (platform === 'web' && stubs[moduleName]) {
    return { type: 'sourceFile', filePath: stubs[moduleName] };
  }
  return (resolveRequest ?? context.resolveRequest)(context, moduleName, platform);
};
module.exports = config;
