import { ref } from 'vue'

export function useRemote() {
  const loading=ref(false),error=ref('')
  async function run(fn) { loading.value=true; error.value=''; try{return await fn()}catch(e){error.value=e.message;throw e}finally{loading.value=false} }
  return {loading,error,run}
}

