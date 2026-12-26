class WhaleMic extends AudioWorkletProcessor {
 constructor(){super();this.chunk=new Float32Array(Math.round(sampleRate*.04));this.offset=0;}
 process(inputs,outputs){
  const input=inputs[0]?.[0];
  if(input){for(let i=0;i<input.length;i++){this.chunk[this.offset++]=input[i];if(this.offset===this.chunk.length){this.port.postMessage(this.chunk,[this.chunk.buffer]);this.chunk=new Float32Array(Math.round(sampleRate*.04));this.offset=0;}}}
  return true;
 }
}
registerProcessor('whale-mic',WhaleMic);
