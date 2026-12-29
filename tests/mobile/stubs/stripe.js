// @stripe/stripe-react-native sur le web (tests de release) : jamais appelé avec le
// prestataire de paiement simulé, une erreur explicite sinon.
const React = require('react');

// Importé par la mise en page racine : charge aussi le remplacement d'Alert.alert sur le web
require('./web-alert');

const unavailable = async () => ({
  error: { code: 'Failed', message: 'Stripe natif indisponible dans le build de test' },
});

exports.StripeProvider = ({ children }) => React.createElement(React.Fragment, null, children);
exports.useStripe = () => ({ initPaymentSheet: unavailable, presentPaymentSheet: unavailable });
