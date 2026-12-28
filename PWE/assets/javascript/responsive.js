/* responsive.js - ukazkova stranka Pages/responsive: prepinani sirky ramu podle zarizeni.
 *
 * Odkaz s atributem data-pwe-device="desktop | tablet-v | tablet-h | mobile" nastavi stejnojmennou
 * tridu prvku #iframe-container a oznaci se jako aktivni.
 */

$(document).on('click', '#devices [data-pwe-device]', function(event) {
    var device = this.getAttribute('data-pwe-device');
    event.preventDefault();
    $('#iframe-container').removeClass().addClass(device);
    $('#devices li a').each(function() {
        $(this).toggleClass('active', this.getAttribute('data-pwe-device') === device);
    });
});
